///|
/// A nonempty portion of one directed path leg in one indexed component.
/// For a non-isolated span, location describes its open interior. Endpoints
/// belong to the boundary when their corresponding witness is present.
/// Fractions are approximate, but ordering and isolation are decided exactly.
#derive(Debug, Eq)
pub(all) struct PathSpan {
  id : Int32
  part : Int32
  component : Int32
  start_fraction : Double
  end_fraction : Double
  location : Location
  isolated : Bool
  start_boundary : BoundaryWitness?
  end_boundary : BoundaryWitness?
}

///|
#derive(Debug)
pub(all) struct PathTraceReport {
  revision : Int32
  nodes_visited : Int32
  entries_tested : Int32
  candidates : Int32
  spans : Array[PathSpan]
}

///|
// All fractions have a positive denominator. Keep this representation until
// the public result has been sorted, including cuts from distinct regions.
priv struct RouteFraction {
  num : @bigint.BigInt
  den : @bigint.BigInt
}

///|
fn route_fraction(num : @bigint.BigInt, den : @bigint.BigInt) -> RouteFraction {
  if den.compare_int(0) < 0 {
    { num: -num, den: -den, }
  } else {
    { num, den, }
  }
}

///|
fn RouteFraction::valid(self : RouteFraction) -> Bool {
  self.num.compare_int(0) >= 0 && self.num <= self.den
}

///|
fn RouteFraction::order(self : RouteFraction, other : RouteFraction) -> Int32 {
  (self.num * other.den).compare(other.num * self.den)
}

///|
// A mediant lies strictly between its two distinct input fractions. Unlike a
// binary64 midpoint it cannot land on either endpoint of a very narrow gap.
fn RouteFraction::between(
  self : RouteFraction,
  other : RouteFraction,
) -> RouteFraction {
  { num: self.num + other.num, den: self.den + other.den, }
}

///|
fn RouteFraction::approximation(self : RouteFraction) -> Double {
  if self.num.is_zero() {
    return 0.0
  }
  if self.num == self.den {
    return 1.0
  }
  let ns = (self.num.bit_length() - 54).max(0)
  let ds = (self.den.bit_length() - 54).max(0)
  let n = (self.num >> ns).to_double()
  let d = (self.den >> ds).to_double()
  @math.scalbn(n / d, ns - ds).clamp(min=0.0, max=1.0)
}

///|
priv struct RouteCut {
  parameter : RouteFraction
  boundary : BoundaryWitness?
}

///|
priv struct RouteVertex {
  x : @bigint.BigInt
  y : @bigint.BigInt
}

///|
fn RouteVertex::minus(a : RouteVertex, b : RouteVertex) -> RouteVertex {
  { x: a.x - b.x, y: a.y - b.y, }
}

///|
fn RouteVertex::cross(a : RouteVertex, b : RouteVertex) -> @bigint.BigInt {
  a.x * b.y - a.y * b.x
}

///|
priv struct ExactRoute {
  origin : RouteVertex
  direction : RouteVertex
  rings : Array[Array[RouteVertex]]
}

///|
// Convert all vertices once per candidate component to the same power-of-two
// unit. The unit cancels in ratios and signs; no absolute tolerance is needed.
fn ExactRoute::new(segment : Segment, polygon : Polygon) -> ExactRoute {
  let input = [segment.start, segment.end]
  for r in 0..<(polygon.holes.length() + 1) {
    for point in proximity_ring(polygon, r) {
      input.push(point)
    }
  }
  let (values, _) = exact_coordinates(input)
  let origin : RouteVertex = { x: values[0], y: values[1], }
  let direction : RouteVertex = {
    x: values[2] - values[0],
    y: values[3] - values[1],
  }
  let rings : Array[Array[RouteVertex]] = []
  let mut offset = 4
  for r in 0..<(polygon.holes.length() + 1) {
    let points : Array[RouteVertex] = []
    for _ in proximity_ring(polygon, r) {
      points.push({ x: values[offset], y: values[offset + 1], })
      offset += 2
    }
    rings.push(points)
  }
  { origin, direction, rings, }
}

///|
fn ExactRoute::parameter(
  self : ExactRoute,
  point : RouteVertex,
) -> RouteFraction {
  let delta = point.minus(self.origin)
  if self.direction.x.is_zero() {
    route_fraction(delta.y, self.direction.y)
  } else {
    route_fraction(delta.x, self.direction.x)
  }
}

///|
fn append_route_cut(
  cuts : Array[RouteCut],
  parameter : RouteFraction,
  witness : BoundaryWitness,
) -> Unit {
  if parameter.valid() {
    cuts.push({ parameter, boundary: Some(witness), })
  }
}

///|
// Solve O + tD = A + u(B - A) with signed determinants. Parallel lines are
// handled separately, retaining both ends of a collinear intersection.
fn ExactRoute::edge_cuts(
  self : ExactRoute,
  a : RouteVertex,
  b : RouteVertex,
  witness : BoundaryWitness,
  cuts : Array[RouteCut],
) -> Unit {
  let edge = b.minus(a)
  let delta = a.minus(self.origin)
  let denominator = self.direction.cross(edge)
  let side = delta.cross(self.direction)
  if !denominator.is_zero() {
    let u = route_fraction(side, denominator)
    if u.valid() {
      let t = route_fraction(delta.cross(edge), denominator)
      append_route_cut(cuts, t, witness)
    }
    return
  }
  if !side.is_zero() {
    return
  }
  let first = self.parameter(a)
  let last = self.parameter(b)
  let (lo, hi) = if first.order(last) <= 0 {
    (first, last)
  } else {
    (last, first)
  }
  if hi.num.compare_int(0) < 0 || lo.num > lo.den {
    return
  }
  // Clip to [0, 1], even when both edge endpoints fall outside the leg.
  let left = if lo.num.compare_int(0) < 0 {
    RouteFraction::{ num: @bigint.BigInt::from_int(0), den: lo.den, }
  } else {
    lo
  }
  let right = if hi.num > hi.den {
    RouteFraction::{ num: hi.den, den: hi.den, }
  } else {
    hi
  }
  append_route_cut(cuts, left, witness)
  append_route_cut(cuts, right, witness)
}

///|
// A ray through a ring vertex may produce two edge events at the same t.
// Collapse by exact parameter and prefer the lowest (ring, edge) witness.
fn compare_route_cuts(a : RouteCut, b : RouteCut) -> Int32 {
  let t = a.parameter.order(b.parameter)
  if t != 0 {
    return t
  }
  match (a.boundary, b.boundary) {
    (Some(x), Some(y)) =>
      if x.ring == y.ring {
        x.edge.compare(y.edge)
      } else {
        x.ring.compare(y.ring)
      }
    (Some(_), None) => -1
    (None, Some(_)) => 1
    (None, None) => 0
  }
}

///|
fn ExactRoute::cuts(
  self : ExactRoute,
  bounds : BBox,
  polygon : Polygon,
) -> Array[RouteCut] {
  let one = @bigint.BigInt::from_int(1)
  let zero = @bigint.BigInt::from_int(0)
  let cuts : Array[RouteCut] = [
    { parameter: { num: zero, den: one, }, boundary: None, },
    { parameter: { num: one, den: one, }, boundary: None, },
  ]
  for ring, vertices in self.rings {
    let original = proximity_ring(polygon, ring)
    for edge, a in vertices {
      let segment = edge_at(original, edge)
      if bounds.intersects(segment_envelope(segment)) {
        let b = vertices[(edge + 1) % vertices.length()]
        self.edge_cuts(a, b, { ring, edge, segment, }, cuts)
      }
    }
  }
  cuts.sort_by(compare_route_cuts)
  let unique : Array[RouteCut] = []
  for cut in cuts {
    if unique.last() is Some(previous) &&
      previous.parameter.order(cut.parameter) == 0 {
      continue
    }
    unique.push(cut)
  }
  unique
}

///|
// Point-in-polygon for the rational location O + tD. Multiply by the same
// positive denominator before all comparisons. Validated holes are disjoint,
// so parity over all rings agrees with filled-shell minus hole interiors.
fn ExactRoute::locate(self : ExactRoute, t : RouteFraction) -> Location {
  let x = self.origin.x * t.den + self.direction.x * t.num
  let y = self.origin.y * t.den + self.direction.y * t.num
  let mut odd = false
  for vertices in self.rings {
    for edge, a in vertices {
      let b = vertices[(edge + 1) % vertices.length()]
      let ay = a.y * t.den
      let by = b.y * t.den
      if (ay < y && by < y) || (ay > y && by > y) {
        continue
      }
      let ax = a.x * t.den
      let orient = (b.x - a.x) * (y - ay) - (b.y - a.y) * (x - ax)
      let sign = orient.compare_int(0)
      if sign == 0 {
        let bx = b.x * t.den
        if (ax <= x && x <= bx) || (bx <= x && x <= ax) {
          return OnBoundary
        }
      }
      if (ay <= y && y < by && sign > 0) || (by <= y && y < ay && sign < 0) {
        odd = !odd
      }
    }
  }
  if odd {
    Inside
  } else {
    Outside
  }
}

///|
priv struct RouteInterval {
  start : RouteCut
  end : RouteCut
  location : Location
}

///|
// Each open interval between distinct consecutive cuts has constant
// membership. Preserve a point-only touch when both adjacent intervals
// are outside (or absent at the endpoints).
fn trace_component(
  segment : Segment,
  polygon : Polygon,
) -> Array[RouteInterval] {
  if segment.start == segment.end {
    let report = polygon.locate(segment.start)
    if report.location == Outside {
      return []
    }
    let zero = @bigint.BigInt::from_int(0)
    let one = @bigint.BigInt::from_int(1)
    return [
      {
        start: {
          parameter: { num: zero, den: one, },
          boundary: report.boundary,
        },
        end: { parameter: { num: one, den: one, }, boundary: report.boundary, },
        location: report.location,
      },
    ]
  }
  let route = ExactRoute::new(segment, polygon)
  let cuts = route.cuts(segment_envelope(segment), polygon)
  let result : Array[RouteInterval] = []
  let mut previous = Outside
  for i, start in cuts {
    let next = if i + 1 < cuts.length() {
      route.locate(start.parameter.between(cuts[i + 1].parameter))
    } else {
      Outside
    }
    if previous == Outside && next == Outside && start.boundary is Some(_) {
      result.push({ start, end: start, location: OnBoundary, })
    }
    if next != Outside {
      result.push({ start, end: cuts[i + 1], location: next, })
    }
    previous = next
  }
  result
}

///|
priv struct RouteVisit {
  id : Int32
  component : Int32
  interval : RouteInterval
}

///|
fn compare_route_visits(a : RouteVisit, b : RouteVisit) -> Int32 {
  let time = a.interval.start.parameter.order(b.interval.start.parameter)
  if time != 0 {
    return time
  }
  if a.id != b.id {
    return a.id.compare(b.id)
  }
  a.component.compare(b.component)
}

///|
fn RouteVisit::span(self : RouteVisit, part : Int32) -> PathSpan {
  let interval = self.interval
  let first = interval.start.parameter
  let last = interval.end.parameter
  {
    id: self.id,
    component: self.component,
    part,
    start_fraction: first.approximation(),
    end_fraction: last.approximation(),
    location: interval.location,
    isolated: first.order(last) == 0,
    start_boundary: interval.start.boundary,
    end_boundary: interval.end.boundary,
  }
}

///|
/// Clip a path to indexed regions. Each leg is independent, including repeated
/// vertices. A stationary leg inside the set occupies its full parameter range.
/// Ordered by leg, exact entry parameter, signed ID and component.
pub fn RegionIndex::trace_path(
  self : RegionIndex,
  points : Array[Point],
) -> PathTraceReport raise SpatialQueryError {
  if points.length() < 2 {
    raise InvalidSpatialQuery("path requires at least two points")
  }
  let spans : Array[PathSpan] = []
  let candidates : Map[Int32, Bool] = Map([])
  let mut nodes = 0
  let mut tested = 0
  for part in 0..<(points.length() - 1) {
    let leg = Segment::new(points[part], points[part + 1])
    let bounds = segment_envelope(leg)
    let range = self.tree.query(bounds)
    nodes += range.nodes_visited
    tested += range.entries_tested
    let visits : Array[RouteVisit] = []
    for entry in range.entries {
      let id = entry.id
      candidates[id] = true
      guard self.regions.get(id) is Some(region) else { continue }
      for component, polygon in region.polygons {
        if !polygon.bounds.intersects(bounds) {
          continue
        }
        for interval in trace_component(leg, polygon) {
          visits.push({ id, component, interval, })
        }
      }
    }
    visits.sort_by(compare_route_visits)
    for visit in visits {
      spans.push(visit.span(part))
    }
  }
  {
    revision: self.revision,
    nodes_visited: nodes,
    entries_tested: tested,
    candidates: candidates.length(),
    spans,
  }
}
