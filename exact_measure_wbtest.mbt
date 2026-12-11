///|
test "the README determinant of minus one has nonzero area and centroid" {
  let triangle = [
    tp(0.0, 0.0),
    tp(134217728.0, 134217729.0),
    tp(134217729.0, 134217730.0),
  ]
  let p = Polygon::new(triangle)
  assert_eq(signed_area(triangle), -0.5)
  assert_eq(p.area(), 0.5)
  assert_eq(p.centroid(), Some(tp(268435457.0 / 3.0, 268435459.0 / 3.0)))
}

///|
test "inclusive radius keeps a Pythagorean endpoint at exactly 221" {
  let p = tp(21.0, 220.0)
  let box = BBox::new(-1.0, -1.0, 0.0, 0.0)
  let region = Polygon::new([
    tp(-1.0, -1.0),
    tp(0.0, -1.0),
    tp(0.0, 0.0),
    tp(-1.0, 0.0),
  ])
  let index = RegionIndex::new()
  index.insert_polygon(5, region)
  assert_eq(index.within_radius(p, 221.0).hits.length(), 1)
  assert_eq(index.query_corridor([p, p], 221.0).hits.length(), 1)
  assert_eq(box.distance_to_point(p), 221.0)
}

///|
test "narrow asymmetric frame subtracts hole moments before rounding" {
  let lo = 2.7755575615628914e-17 // 2^-55
  let hi = 0.9999999999999999 // 1 - 2^-53
  let a = tp(lo, lo)
  let b = tp(hi, lo)
  let c = tp(hi, hi)
  let d = tp(lo, hi)
  for hole in [[a, b, c, d], [d, c, b, a]] {
    let p = Polygon::new(square(0.0, 0.0, 1.0), holes=[hole])
    // Exact frame area 1-(hi-lo)^2, center (1-(hi-lo)^2*(hi+lo))/(2*area).
    assert_eq(p.area(), 2.7755575615628914e-16)
    assert_eq(p.centroid(), Some(tp(0.65, 0.65)))
  }
}

///|
test "area at half of the smallest binary unit rounds to even" {
  let unit = 1UL.reinterpret_as_double()
  for
    (height, expected) in [
      (unit, 0.0),
      (3.0 * unit, 2.0 * unit),
      (5.0 * unit, 2.0 * unit),
    ] {
    let ring = [tp(0.0, 0.0), tp(1.0, 0.0), tp(0.0, height)]
    assert_eq(signed_area(ring), expected)
    let polygon = Polygon::new(ring)
    assert_eq(polygon.area(), expected)
    if expected == 0.0 {
      assert_eq(polygon.centroid(), None)
    } else {
      assert_eq(polygon.centroid(), Some(tp(1.0 / 3.0, height / 3.0)))
    }
  }
}

///|
test "exact route fraction conversion rounds either halfway direction" {
  let one = @bigint.BigInt::from_int(1)
  let den = one << 54
  let half = one << 53
  let upper = 0.5000000000000002
  assert_eq(route_fraction(half + one, den).approximation(), 0.5)
  assert_eq(
    route_fraction(half + @bigint.BigInt::from_int(3), den).approximation(),
    upper,
  )
}
