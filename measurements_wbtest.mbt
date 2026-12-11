///|
test "distance at a short endpoint does not reconstruct it by subtraction" {
  let a = tp(1.0e16, 0.0)
  let b = tp(1.0, 0.0)
  let p = tp(0.0, 0.0)
  for line in [Segment::new(a, b), Segment::new(b, a)] {
    assert_eq(point_segment_distance(p, line), 1.0)
    assert_eq(point_segment_distance(b, line), 0.0)
    assert_eq(point_segment_distance(tp(1.25, 0.5), line), 0.5)
    assert_eq(segment_distance(line, Segment::new(p, p)), 1.0)
  }
}

///|
test "interior distance survives cancellation in a long diagonal" {
  let a = tp(-1.0e60, -1.0e60)
  let b = tp(1.0e60, 1.0e60)
  for line in [Segment::new(a, b), Segment::new(b, a)] {
    let d = point_segment_distance(tp(1.0, 0.0), line)
    assert_true((d - 0.5.sqrt()).abs() < 1.0e-14)
    assert_eq(point_segment_distance(tp(1.0, 1.0), line), 0.0)
  }
}

///|
test "centroid handles small areas and independent axis scales" {
  for (w, h) in [(1.0e-120, 1.0e-120), (1.0e100, 1.0e-250)] {
    let polygon = Polygon::new([tp(0.0, 0.0), tp(w, 0.0), tp(w, h), tp(0.0, h)])
    guard polygon.centroid() is Some(c) else { fail("missing centroid") }
    assert_eq(polygon.locate(c).location, Inside)
    assert_true((c.x() / w - 0.5).abs() < 1.0e-14)
    assert_true((c.y() / h - 0.5).abs() < 1.0e-14)
  }
}
