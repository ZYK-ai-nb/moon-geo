///|
test "checkpoint preserves winding and edge identity, geographic export normalizes winding" {
  let polygon =
    #|{"type":"Polygon","coordinates":[[[0,0],[0,6],[6,6],[6,0],[0,0]],[[1,1],[4,1],[4,4],[1,4],[1,1]]]}
  let index = build_index(collection(polygon, id="-2147483648"))
  let snapshot = index.snapshot()
  let saved = snapshot_json(snapshot)
  let replay = read_snapshot(saved.stringify())
  assert_true(replay.same_content(snapshot))
  assert_eq(replay.revision(), index.revision())
  let reloaded = replay.build_index()
  for p in [@geo.Point::new(0.0, 2.0), @geo.Point::new(2.0, 1.0)] {
    assert_eq(reloaded.query_point(p).decisions, index.query_point(p).decisions)
  }
  let output = feature_collection(snapshot)
  let normalized = parse_feature_collection(output.stringify())
  assert_eq(normalized[0].0, -2147483648)
  let region = normalized[0].1.polygons()[0]
  assert_true(@geo.signed_area(region.shell()) > 0.0)
  assert_true(@geo.signed_area(region.holes()[0]) < 0.0)
  assert_eq(region.locate(@geo.Point::new(2.0, 2.0)).location, @geo.Outside)
  assert_eq(snapshot_json(index.snapshot()), saved)
}

///|
test "checkpoint permits empty state and a revision unrelated to feature count" {
  let snap = @geo.RegionSnapshot::new([], revision=71)
  let revived = read_snapshot(snapshot_json(snap).stringify())
  assert_eq(revived.length(), 0)
  let index = revived.build_index()
  assert_eq(index.revision(), 71)
  assert_eq(index.query_point(@geo.Point::new(0.0, 0.0)).hits, [])
}

///|
test "planar shapes outside geographic scope cannot be relabelled as GeoJSON" {
  for left in [-181.0, 0.0] {
    let right = if left < -180.0 { -179.0 } else { 181.0 }
    let region = @geo.Polygon::new([
      @geo.Point::new(left, 0.0),
      @geo.Point::new(right, 0.0),
      @geo.Point::new(right, 1.0),
      @geo.Point::new(left, 1.0),
    ])
    let failed = try {
      ignore(geometry_json(@geo.MultiPolygon::from_polygon(region)))
      false
    } catch {
      InvalidGeoJson(_) => true
    }
    assert_true(failed)
  }
}

///|
test "checkpoint identity is stable across multiple components and negative IDs" {
  let region =
    #|{"type":"MultiPolygon","coordinates":[[[[0.1,0.1],[0.2,0.1],[0.2,0.2],[0.1,0.1]]],[[[8,0],[10,0],[9,1],[8,0]]]]}
  let index = build_index(collection(region, id="2147483647"))
  let shape = parse_feature_collection(collection(square_json()))[0].1
  index.insert(-1, shape)
  let initial = index.snapshot()
  let reopened = read_snapshot(snapshot_json(initial).stringify())
  assert_eq(reopened.ids(), [-1, 2147483647])
  assert_true(initial.same_content(reopened))
  assert_eq(initial.diff(reopened).length(), 0)
}
