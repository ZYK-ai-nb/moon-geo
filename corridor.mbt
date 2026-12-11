///|
/// Closest encounter with one region. A positive distance has no contact kind
/// and a minimizing edge. At distance zero the witness follows query_path.
#derive(Debug, Eq)
pub(all) struct CorridorHit {
  id : Int32
  part : Int32
  component : Int32
  distance : Double
  kind : ContactKind?
  boundary : BoundaryWitness?
}

///|
#derive(Debug)
pub(all) struct CorridorReport {
  revision : Int32
  nodes_visited : Int32
  entries_tested : Int32
  candidates : Int32
  hits : Array[CorridorHit]
}

///|
// Bounding rectangles of two segments need not intersect for a corridor hit.
// Compare axis gaps directly rather than expanding an endpoint by radius,
// which could exceed the Point construction limit or round inwards.
fn corridor_bound(a : BBox, b : BBox) -> Double {
  let dx = (a.min_x - b.max_x).max(b.min_x - a.max_x)
  let dy = (a.min_y - b.max_y).max(b.min_y - a.max_y)
  dx.max(dy).max(0.0)
}

///|
fn corridor_refine(
  id : Int32,
  part : Int32,
  component : Int32,
  leg : Segment,
  bounds : BBox,
  polygon : Polygon,
  maximum : Double,
) -> CorridorHit? {
  let lower = corridor_bound(bounds, polygon.bounds)
  if lower > maximum {
    return None
  }
  if segment_contact(polygon, leg, bounds) is Some(contact) {
    return Some({
      id,
      part,
      component,
      distance: 0.0,
      kind: Some(contact.kind),
      boundary: contact.boundary,
    })
  }
  if maximum == 0.0 {
    return None
  }
  // A segment disjoint from the closed region attains its minimum on a
  // shell or hole edge. Both endpoints can be much farther than that minimum.
  let mut best = maximum
  let mut witness : BoundaryWitness? = None
  for ring in 0..<(polygon.holes.length() + 1) {
    let vertices = proximity_ring(polygon, ring)
    for edge in 0..<vertices.length() {
      let side = edge_at(vertices, edge)
      let gap = corridor_bound(bounds, segment_envelope(side))
      if gap > best {
        continue
      }
      let distance = segment_distance(leg, side)
        .max(gap)
        .max(1UL.reinterpret_as_double())
      if distance < best || (distance == best && witness is None) {
        best = distance
        witness = Some({ ring, edge, segment: side, })
      }
    }
  }
  guard witness is Some(_) else { return None }
  Some({ id, part, component, distance: best, kind: None, boundary: witness, })
}

///|
priv struct CorridorSearch {
  candidates : Map[Int32, Bool]
  best : Map[Int32, CorridorHit]
  mut visited : Int32
  mut tested : Int32
}

///|
fn CorridorSearch::leg(
  self : CorridorSearch,
  index : RegionIndex,
  segment : Segment,
  part : Int32,
  radius : Double,
) -> Unit {
  guard index.tree.root is Some(root) else { return }
  let bounds = segment_envelope(segment)
  let pending = [root]
  while pending.pop() is Some(node) {
    self.visited += 1
    if corridor_bound(node.bounds, bounds) > radius {
      continue
    }
    if !node.leaf {
      for child in node.children {
        if corridor_bound(child.bounds, bounds) <= radius {
          pending.push(child)
        }
      }
      continue
    }
    for entry in node.entries {
      self.tested += 1
      let id = entry.id
      let mut threshold = match self.best.get(id) {
        Some(hit) => hit.distance
        None => radius
      }
      if corridor_bound(entry.bounds, bounds) > threshold {
        continue
      }
      if threshold == 0.0 && self.best.contains(id) {
        continue
      }
      self.candidates[id] = true
      guard index.regions.get(id) is Some(region) else { continue }
      for component, polygon in region.polygons {
        if corridor_refine(
            id, part, component, segment, bounds, polygon, threshold,
          )
          is Some(hit) {
          if !self.best.contains(id) || hit.distance < threshold {
            self.best[id] = hit
            threshold = hit.distance
          }
          if threshold == 0.0 {
            break
          }
        }
      }
    }
  }
}

///|
/// Regions within a closed Euclidean distance of any path leg, with circular
/// caps at endpoints. No buffer polygon is built. Hits are sorted by distance
/// then signed ID. Equal encounters retain the first leg and first component.
pub fn RegionIndex::query_corridor(
  self : RegionIndex,
  points : Array[Point],
  radius : Double,
) -> CorridorReport raise SpatialQueryError {
  if points.length() < 2 {
    raise InvalidSpatialQuery("path requires at least two points")
  }
  if !radius.is_finite() || radius < 0.0 {
    raise InvalidSpatialQuery("radius must be finite and nonnegative")
  }
  let search : CorridorSearch = {
    candidates: Map([]),
    best: Map([]),
    visited: 0,
    tested: 0,
  }
  for part in 0..<(points.length() - 1) {
    search.leg(self, Segment::new(points[part], points[part + 1]), part, radius)
  }
  let hits = search.best.values().to_array()
  hits.sort_by(fn(a, b) {
    if a.distance == b.distance {
      a.id.compare(b.id)
    } else {
      a.distance.compare(b.distance)
    }
  })
  {
    revision: self.revision,
    nodes_visited: search.visited,
    entries_tested: search.tested,
    candidates: search.candidates.length(),
    hits,
  }
}
