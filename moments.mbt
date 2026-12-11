///|
// Round (num / den) * 2^exponent with a positive denominator. Choose the
// final binary64 unit first, so ties and subnormal results are rounded once.
fn scaled_ratio(
  num : @bigint.BigInt,
  den : @bigint.BigInt,
  exponent : Int32,
) -> Double {
  if num.is_zero() {
    return 0.0
  }
  let magnitude = num.abs()
  let power = magnitude.bit_length() - den.bit_length()
  let above = if power >= 0 {
    magnitude >= den << power
  } else {
    magnitude << -power >= den
  }
  let leading = if above { power } else { power - 1 }
  let unit = (exponent + leading - 52).max(-1074)
  let top = magnitude << (exponent - unit).max(0)
  let bottom = den << (unit - exponent).max(0)
  let whole = top / bottom
  let halfway = ((top - whole * bottom) << 1).compare(bottom)
  let bits = whole.to_uint64()
  let rounded = if halfway > 0 || (halfway == 0 && (bits & 1UL) != 0UL) {
    bits + 1UL
  } else {
    bits
  }
  let result = @math.scalbn(rounded.to_double(), unit)
  if num.compare_int(0) < 0 {
    -result
  } else {
    result
  }
}

///|
// Signed area and first moments in a shared dyadic grid. An area unit is
// 2^(2*exponent)/2 and a first-moment unit is 2^(3*exponent)/6.
priv struct RingMoments {
  twice : @bigint.BigInt
  x : @bigint.BigInt
  y : @bigint.BigInt
}

///|
fn ring_moments(
  coords : Array[@bigint.BigInt],
  offset : Int32,
  length : Int32,
  first~ : Bool,
) -> RingMoments {
  let mut twice = @bigint.BigInt::from_int(0)
  let mut x = twice
  let mut y = twice
  let mut prev = offset + 2 * (length - 1)
  for i in 0..<length {
    let cur = offset + 2 * i
    let cross = coords[prev] * coords[cur + 1] - coords[prev + 1] * coords[cur]
    twice += cross
    if first {
      x += (coords[prev] + coords[cur]) * cross
      y += (coords[prev + 1] + coords[cur + 1]) * cross
    }
    prev = cur
  }
  { twice, x, y, }
}

///|
fn RingMoments::area(self : RingMoments, exponent : Int32) -> Double {
  scaled_ratio(self.twice, @bigint.BigInt::from_int(1), 2 * exponent - 1)
}

///|
/// Signed shoelace area of any ring, including self-intersections. Products
/// and cancellation use exact input values. Only the result rounds to Double.
pub fn signed_area(ring : Array[Point]) -> Double {
  if ring.length() < 3 {
    return 0.0
  }
  let (values, exponent) = exact_coordinates(ring)
  ring_moments(values, 0, ring.length(), first=false).area(exponent)
}

///|
// All contours share a grid. Deduct the interior rings before converting to
// floating point, even when a hole would round to the same area as the shell.
fn Polygon::moments(self : Polygon, first~ : Bool) -> (RingMoments, Int32) {
  let points = self.shell.copy()
  for hole in self.holes {
    points.append(hole)
  }
  let (values, exponent) = exact_coordinates(points)
  let mut offset = 0
  let mut twice = @bigint.BigInt::from_int(0)
  let mut x = twice
  let mut y = twice
  for r in 0..<(self.holes.length() + 1) {
    let size = if r == 0 {
      self.shell.length()
    } else {
      self.holes[r - 1].length()
    }
    let term = ring_moments(values, offset, size, first~)
    if (term.twice.compare_int(0) < 0) == (r == 0) {
      twice -= term.twice
      x -= term.x
      y -= term.y
    } else {
      twice += term.twice
      x += term.x
      y += term.y
    }
    offset += 2 * size
  }
  ({ twice, x, y, }, exponent)
}

///|
pub fn Polygon::area(self : Polygon) -> Double {
  let (total, exponent) = self.moments(first=false)
  total.area(exponent)
}

///|
/// Keep the established None result when the reported area underflows to zero.
pub fn Polygon::centroid(self : Polygon) -> Point? {
  let (total, exponent) = self.moments(first=true)
  if total.area(exponent) == 0.0 {
    return None
  }
  let den = total.twice * @bigint.BigInt::from_int(3)
  Some({
    x: scaled_ratio(total.x, den, exponent),
    y: scaled_ratio(total.y, den, exponent),
  })
}
