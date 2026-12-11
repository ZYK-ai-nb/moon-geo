///|
/// Validated planar coordinates use caller-chosen units, not longitude/latitude.
/// The coordinate limit keeps squared distances and bounding-box areas finite.
#derive(Debug)
pub suberror GeoError {
  InvalidCoordinate
  InvalidBounds
  InvalidRing(String)
  InvalidPolygon(String)
  InvalidCapacity
  DuplicateId(Int32)
  RevisionExhausted
}

///|
#derive(Debug, Eq)
struct Point {
  x : Double
  y : Double
}

///|
pub fn Point::new(x : Double, y : Double) -> Point raise GeoError {
  if x.is_nan() || y.is_nan() || x.abs() > 1.0e100 || y.abs() > 1.0e100 {
    raise InvalidCoordinate
  }
  { x, y, }
}

///|
pub fn Point::x(self : Point) -> Double {
  self.x
}

///|
pub fn Point::y(self : Point) -> Double {
  self.y
}

///|
#derive(Debug, Eq)
struct Segment {
  start : Point
  end : Point
}

///|
pub fn Segment::new(start : Point, end : Point) -> Segment {
  { start, end, }
}

///|
pub fn Segment::start(self : Segment) -> Point {
  self.start
}

///|
pub fn Segment::end(self : Segment) -> Point {
  self.end
}

///|
#derive(Debug, Eq)
struct BBox {
  min_x : Double
  min_y : Double
  max_x : Double
  max_y : Double
}

///|
pub fn BBox::new(
  min_x : Double,
  min_y : Double,
  max_x : Double,
  max_y : Double,
) -> BBox raise GeoError {
  ignore(Point::new(min_x, min_y))
  ignore(Point::new(max_x, max_y))
  if min_x > max_x || min_y > max_y {
    raise InvalidBounds
  }
  { min_x, min_y, max_x, max_y, }
}

///|
pub fn BBox::min_x(self : BBox) -> Double {
  self.min_x
}

///|
pub fn BBox::min_y(self : BBox) -> Double {
  self.min_y
}

///|
pub fn BBox::max_x(self : BBox) -> Double {
  self.max_x
}

///|
pub fn BBox::max_y(self : BBox) -> Double {
  self.max_y
}

///|
pub fn BBox::contains(self : BBox, p : Point) -> Bool {
  p.x >= self.min_x &&
  p.x <= self.max_x &&
  p.y >= self.min_y &&
  p.y <= self.max_y
}

///|
pub fn BBox::intersects(self : BBox, other : BBox) -> Bool {
  self.min_x <= other.max_x &&
  other.min_x <= self.max_x &&
  self.min_y <= other.max_y &&
  other.min_y <= self.max_y
}

///|
pub fn BBox::union(self : BBox, other : BBox) -> BBox {
  {
    min_x: self.min_x.min(other.min_x),
    min_y: self.min_y.min(other.min_y),
    max_x: self.max_x.max(other.max_x),
    max_y: self.max_y.max(other.max_y),
  }
}

///|
pub fn BBox::area(self : BBox) -> Double {
  (self.max_x - self.min_x) * (self.max_y - self.min_y)
}

///|
fn points_bounds(points : Array[Point]) -> BBox {
  let first = points[0]
  let mut bounds = {
    min_x: first.x,
    min_y: first.y,
    max_x: first.x,
    max_y: first.y,
  }
  for p in points {
    bounds = bounds.union({ min_x: p.x, min_y: p.y, max_x: p.x, max_y: p.y, })
  }
  bounds
}

///|
#derive(Debug, Eq)
pub(all) enum SegmentRelation {
  Disjoint
  Touch(Point)
  Cross
  Overlap(Segment)
}

///|
pub fn point_on_segment(p : Point, segment : Segment) -> Bool {
  orientation(segment.start, segment.end, p) == Collinear &&
  p.x >= segment.start.x.min(segment.end.x) &&
  p.x <= segment.start.x.max(segment.end.x) &&
  p.y >= segment.start.y.min(segment.end.y) &&
  p.y <= segment.start.y.max(segment.end.y)
}

///|
fn point_compare(a : Point, b : Point) -> Int32 {
  let x = a.x.compare(b.x)
  if x != 0 {
    x
  } else {
    a.y.compare(b.y)
  }
}

///|
pub fn segment_relation(a : Segment, b : Segment) -> SegmentRelation {
  let a1 = orientation(a.start, a.end, b.start)
  let a2 = orientation(a.start, a.end, b.end)
  let b1 = orientation(b.start, b.end, a.start)
  let b2 = orientation(b.start, b.end, a.end)
  let touches : Array[Point] = []
  for p in [a.start, a.end, b.start, b.end] {
    if point_on_segment(p, a) && point_on_segment(p, b) && !touches.contains(p) {
      touches.push(p)
    }
  }
  if touches.length() > 1 {
    touches.sort_by(point_compare)
    return Overlap(Segment::new(touches[0], touches[touches.length() - 1]))
  }
  if touches.length() == 1 {
    return Touch(touches[0])
  }
  if a1 != Collinear &&
    a2 != Collinear &&
    a1 != a2 &&
    b1 != Collinear &&
    b2 != Collinear &&
    b1 != b2 {
    Cross
  } else {
    Disjoint
  }
}

///|
fn hypot(x : Double, y : Double) -> Double {
  let scale = x.abs().max(y.abs())
  if scale == 0.0 {
    return 0.0
  }
  // Power-of-two scaling preserves binary significands. Dividing by the
  // larger coordinate instead rounded the 21-220-221 triangle above 221.
  let bits = ((scale.reinterpret_as_uint64() >> 52) & 0x7ffUL).to_int()
  let shift = bits.max(1) - 1023
  let u = @math.scalbn(x, -shift)
  let v = @math.scalbn(y, -shift)
  @math.scalbn((u * u + v * v).sqrt(), shift)
}

///|
// Resolve a nearly cancelled projection or determinant from the original
// binary coordinates. Keep powers of two separate until the final division.
fn distance_fallback(p : Point, a : Point, b : Point) -> Double {
  let (v, exponent) = exact_coordinates([a, b, p])
  let dx = v[2] - v[0]
  let dy = v[3] - v[1]
  let px = v[4] - v[0]
  let py = v[5] - v[1]
  let dot = px * dx + py * dy
  if dot.compare_int(0) <= 0 {
    return hypot(p.x - a.x, p.y - a.y)
  }
  if dot >= dx * dx + dy * dy {
    return hypot(p.x - b.x, p.y - b.y)
  }
  let det = (dx * py - dy * px).abs()
  if det.is_zero() {
    return 0.0
  }
  let x = dx.abs()
  let y = dy.abs()
  let ds = (det.bit_length() - 54).max(0)
  let ls = (x.bit_length().max(y.bit_length()) - 54).max(0)
  let length = hypot((x >> ls).to_double(), (y >> ls).to_double())
  @math.scalbn((det >> ds).to_double() / length, exponent + ds - ls)
}

///|
pub fn point_segment_distance(p : Point, segment : Segment) -> Double {
  let a = segment.start
  let b = segment.end
  let dx = b.x - a.x
  let dy = b.y - a.y
  if dx == 0.0 || dy == 0.0 {
    // Includes zero-length segments. Clamping uses the actual endpoints.
    let x = p.x.clamp(min=a.x.min(b.x), max=a.x.max(b.x))
    let y = p.y.clamp(min=a.y.min(b.y), max=a.y.max(b.y))
    return hypot(p.x - x, p.y - y)
  }
  let ax = p.x - a.x
  let ay = p.y - a.y
  let bx = p.x - b.x
  let by = p.y - b.y
  let start = ax * dx + ay * dy
  let end = bx * dx + by * dy
  let det = dx * ay - dy * ax
  let bound = 1.0e-14
  if start.abs() <= bound * ((ax * dx).abs() + (ay * dy).abs()) ||
    end.abs() <= bound * ((bx * dx).abs() + (by * dy).abs()) ||
    det.abs() <= bound * ((dx * ay).abs() + (dy * ax).abs()) ||
    det.abs() < 1.0e-290 ||
    start.abs() < 1.0e-290 ||
    end.abs() < 1.0e-290 {
    return distance_fallback(p, a, b)
  }
  if start < 0.0 {
    return hypot(ax, ay)
  }
  if end > 0.0 {
    return hypot(bx, by)
  }
  det.abs() / hypot(dx, dy)
}

///|
pub fn segment_distance(a : Segment, b : Segment) -> Double {
  if segment_relation(a, b) != Disjoint {
    return 0.0
  }
  point_segment_distance(a.start, b)
  .min(point_segment_distance(a.end, b))
  .min(point_segment_distance(b.start, a))
  .min(point_segment_distance(b.end, a))
}

///|
/// The monotone-chain hull contains extreme vertices only, in CCW order.
pub fn convex_hull(input : Array[Point]) -> Array[Point] {
  let sorted = input.copy()
  sorted.sort_by(point_compare)
  let points : Array[Point] = []
  for p in sorted {
    if points.last() != Some(p) {
      points.push(p)
    }
  }
  if points.length() <= 2 {
    return points
  }
  let lower : Array[Point] = []
  let upper : Array[Point] = []
  for p in points {
    while lower.length() >= 2 &&
          orientation(lower[lower.length() - 2], lower[lower.length() - 1], p) !=
          CCW {
      ignore(lower.pop())
    }
    lower.push(p)
  }
  for i = points.length() - 1; i >= 0; i = i - 1 {
    let p = points[i]
    while upper.length() >= 2 &&
          orientation(upper[upper.length() - 2], upper[upper.length() - 1], p) !=
          CCW {
      ignore(upper.pop())
    }
    upper.push(p)
  }
  ignore(lower.pop())
  ignore(upper.pop())
  for p in upper {
    lower.push(p)
  }
  lower
}
