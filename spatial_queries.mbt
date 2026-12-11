///|
/// Evidence for a nonempty closed-set intersection. These labels describe
/// one witness, not mutually exclusive DE-9IM predicates on entire shapes.
#derive(Debug, Eq)
pub(all) enum ContactKind {
  Crossing
  SharedEdge
  Touching
  QueryVertexInside
  RegionVertexInside
  InteriorPassage
}

///|
pub fn ContactKind::label(self : ContactKind) -> String {
  match self {
    Crossing => "Crossing"
    SharedEdge => "SharedEdge"
    Touching => "Touching"
    QueryVertexInside => "QueryVertexInside"
    RegionVertexInside => "RegionVertexInside"
    InteriorPassage => "InteriorPassage"
  }
}

///|
/// component indexes the stored MultiPolygon; part indexes the supplied
/// leg or supplied polygon component. Both indices start at zero.
#derive(Debug, Eq)
pub(all) struct RegionContact {
  id : Int32
  component : Int32
  part : Int32
  kind : ContactKind
  boundary : BoundaryWitness?
}

///|
/// One witness per hit. Candidate IDs are counted once even when several
/// query parts share an envelope. Traversal counters include repeated visits.
#derive(Debug)
pub(all) struct SpatialQueryReport {
  revision : Int32
  nodes_visited : Int32
  entries_tested : Int32
  candidates : Int32
  hits : Array[Int32]
  contacts : Array[RegionContact]
}

///|
priv struct SpatialEvidence {
  kind : ContactKind
  boundary : BoundaryWitness?
}

///|
fn boundary_evidence(
  kind : ContactKind,
  ring : Int32,
  edge : Int32,
  segment : Segment,
) -> SpatialEvidence {
  { kind, boundary: Some({ ring, edge, segment, }), }
}

///|
fn prefer_evidence(
  previous : SpatialEvidence?,
  current : SpatialEvidence,
) -> SpatialEvidence {
  guard previous is Some(saved) else { return current }
  match (saved.kind, current.kind) {
    (Crossing, _) => saved
    (_, Crossing) => current
    (Touching, SharedEdge) => current
    _ => saved
  }
}

///|
// Inspect every ring. An edge of a hole is part of the closed region,
// while a path that stays entirely within the hole is disjoint.
fn segment_contact(
  polygon : Polygon,
  segment : Segment,
  bounds : BBox,
) -> SpatialEvidence? {
  if !polygon.bounds.intersects(bounds) {
    return None
  }
  let start = polygon.locate(segment.start)
  if segment.start == segment.end {
    return match start.location {
      OnBoundary => Some({ kind: Touching, boundary: start.boundary, })
      Inside => Some({ kind: QueryVertexInside, boundary: None, })
      Outside => None
    }
  }
  let mut witness : SpatialEvidence? = None
  let mut first_touch : Point? = None
  let mut distinct_touches = false
  for ring in 0..<(polygon.holes.length() + 1) {
    let vertices = proximity_ring(polygon, ring)
    for edge in 0..<vertices.length() {
      let line = edge_at(vertices, edge)
      if !bounds.intersects(segment_envelope(line)) {
        continue
      }
      match segment_relation(segment, line) {
        Disjoint => ()
        Cross => return Some(boundary_evidence(Crossing, ring, edge, line))
        Overlap(_) => {
          let evidence = boundary_evidence(SharedEdge, ring, edge, line)
          witness = Some(prefer_evidence(witness, evidence))
          distinct_touches = true
        }
        Touch(p) => {
          match first_touch {
            None => first_touch = Some(p)
            Some(previous) => if previous != p { distinct_touches = true }
          }
          if witness is None {
            witness = Some(boundary_evidence(Touching, ring, edge, line))
          }
        }
      }
    }
  }
  let finish = polygon.locate(segment.end)
  if start.location == Inside || finish.location == Inside {
    return Some({ kind: QueryVertexInside, boundary: None, })
  }
  // Both endpoints can be outside while the segment enters and leaves at
  // vertices. No edge pair then has a proper crossing. Test the actual spans.
  if distinct_touches && witness is Some(touched) {
    let spans = trace_component(segment, polygon)
    if spans.any(fn(span) { span.location == Inside }) {
      return Some({ kind: InteriorPassage, boundary: touched.boundary, })
    }
  }
  witness
}

///|
// When boundaries are disjoint and neither filled polygon contains a shell
// vertex of the other, their interiors cannot intersect. Check containment in
// both directions: the smaller polygon might instead sit entirely in a hole.
fn polygon_contact(stored : Polygon, query : Polygon) -> SpatialEvidence? {
  if !stored.bounds.intersects(query.bounds) {
    return None
  }
  let mut witness : SpatialEvidence? = None
  for ring in 0..<(stored.holes.length() + 1) {
    let vertices = proximity_ring(stored, ring)
    for edge in 0..<vertices.length() {
      let side = edge_at(vertices, edge)
      let bounds = segment_envelope(side)
      if !bounds.intersects(query.bounds) {
        continue
      }
      for other in 0..<(query.holes.length() + 1) {
        let other_vertices = proximity_ring(query, other)
        for i in 0..<other_vertices.length() {
          let line = edge_at(other_vertices, i)
          if !bounds.intersects(segment_envelope(line)) {
            continue
          }
          match segment_relation(side, line) {
            Disjoint => ()
            Cross => return Some(boundary_evidence(Crossing, ring, edge, side))
            Overlap(_) => {
              let evidence = boundary_evidence(SharedEdge, ring, edge, side)
              witness = Some(prefer_evidence(witness, evidence))
            }
            Touch(_) =>
              if witness is None {
                witness = Some(boundary_evidence(Touching, ring, edge, side))
              }
          }
        }
      }
    }
  }
  if witness is Some(_) {
    return witness
  }
  if stored.locate(query.shell[0]).location == Inside {
    return Some({ kind: QueryVertexInside, boundary: None, })
  }
  if query.locate(stored.shell[0]).location == Inside {
    return Some({ kind: RegionVertexInside, boundary: None, })
  }
  None
}

///|
/// Closed intersection. Coincident boundaries and isolated contacts count.
pub fn Polygon::intersects_polygon(self : Polygon, other : Polygon) -> Bool {
  polygon_contact(self, other) is Some(_)
}

///|
pub fn Polygon::intersects_segment(self : Polygon, segment : Segment) -> Bool {
  segment_contact(self, segment, segment_envelope(segment)) is Some(_)
}

///|
priv enum RegionProbe {
  LineProbe(Segment)
  AreaProbe(Polygon)
}

///|
fn RegionProbe::bounds(self : RegionProbe) -> BBox {
  match self {
    LineProbe(segment) => segment_envelope(segment)
    AreaProbe(polygon) => polygon.bounds
  }
}

///|
// Intersect only the components whose own boxes overlap this query part.
// A broad MultiPolygon envelope may span arbitrarily large empty gaps.
fn RegionProbe::contact(
  self : RegionProbe,
  id : Int32,
  part : Int32,
  region : MultiPolygon,
) -> RegionContact? {
  let envelope = self.bounds()
  for component, polygon in region.polygons {
    if !polygon.bounds.intersects(envelope) {
      continue
    }
    let result = match self {
      LineProbe(segment) => segment_contact(polygon, segment, envelope)
      AreaProbe(shape) => polygon_contact(polygon, shape)
    }
    if result is Some(witness) {
      return Some({
        id,
        part,
        component,
        kind: witness.kind,
        boundary: witness.boundary,
      })
    }
  }
  None
}

///|
fn indexed_intersections(
  index : RegionIndex,
  probes : Array[RegionProbe],
) -> SpatialQueryReport {
  let candidates : Map[Int32, Bool] = Map([])
  let contacts : Array[RegionContact] = []
  let mut nodes = 0
  let mut tested = 0
  for part, probe in probes {
    let range = index.tree.query(probe.bounds())
    nodes += range.nodes_visited
    tested += range.entries_tested
    for entry in range.entries {
      let id = entry.id
      // An envelope false positive on an earlier leg does not settle later legs.
      if candidates.get(id) == Some(true) {
        continue
      }
      candidates[id] = false
      guard index.regions.get(id) is Some(region) else { continue }
      if probe.contact(id, part, region) is Some(contact) {
        candidates[id] = true
        contacts.push(contact)
      }
    }
  }
  contacts.sort_by(fn(a, b) { a.id.compare(b.id) })
  {
    revision: index.revision,
    nodes_visited: nodes,
    entries_tested: tested,
    candidates: candidates.length(),
    hits: contacts.map(fn(hit) { hit.id }),
    contacts,
  }
}

///|
/// Intersect a closed rectangle. Degenerate input is a point or a segment,
/// never an invalid polygon. Positive-area rectangles need no ring validation:
/// the four distinct corners are already in counterclockwise order.
pub fn RegionIndex::query_box(
  self : RegionIndex,
  bounds : BBox,
) -> SpatialQueryReport {
  let lo : Point = { x: bounds.min_x, y: bounds.min_y, }
  let hi : Point = { x: bounds.max_x, y: bounds.max_y, }
  if lo.x == hi.x || lo.y == hi.y {
    return self.query_segment(Segment::new(lo, hi))
  }
  let rectangle : Polygon = {
    shell: [lo, { x: hi.x, y: lo.y, }, hi, { x: lo.x, y: hi.y, }],
    holes: [],
    bounds,
  }
  indexed_intersections(self, [AreaProbe(rectangle)])
}

///|
/// Segment endpoints and contacts along edges are included.
pub fn RegionIndex::query_segment(
  self : RegionIndex,
  segment : Segment,
) -> SpatialQueryReport {
  indexed_intersections(self, [LineProbe(segment)])
}

///|
/// Each region is reported once, with evidence from its first intersecting
/// leg and then its first intersecting component in stored component order.
/// Use trace_path for ordered intervals, repeated visits and point contacts.
pub fn RegionIndex::query_path(
  self : RegionIndex,
  points : Array[Point],
) -> SpatialQueryReport raise SpatialQueryError {
  if points.length() < 2 {
    raise InvalidSpatialQuery("path requires at least two points")
  }
  let probes : Array[RegionProbe] = []
  for i in 1..<points.length() {
    probes.push(LineProbe(Segment::new(points[i - 1], points[i])))
  }
  indexed_intersections(self, probes)
}

///|
/// Intersect a filled shape, including contacts with hole rims. An empty
/// MultiPolygon has no parts, so no nodes are visited and no hits are returned.
pub fn RegionIndex::query_shape(
  self : RegionIndex,
  shape : MultiPolygon,
) -> SpatialQueryReport {
  indexed_intersections(self, shape.polygons.map(fn(p) { AreaProbe(p) }))
}
