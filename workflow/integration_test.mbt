///|
test "underflow in nonnegative parameters must not act like a real zero" {
  let prefix =
    #|{"regions":{"type":"FeatureCollection","features":[]},"operations":[{"op":"join","weight_property":"amount","points":{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"id":4,"properties":{"amount":
  let between =
    #|}}]}},{"op":"within_radius","point":[0,0],"radius":
  for value in ["-1e-400", "1e-400", "-1", "1e400", "-0e99", "0.00"] {
    let accepted = value == "-0e99" || value == "0.00"
    let text = prefix + value + between + value + "}]}"
    guard @json.parse(@workflow.run(text)) is Object(report) &&
      report.get("results") is Some(Array(rows)) else {
      fail("operation results")
    }
    assert_eq(rows.length(), 2)
    for row in rows {
      guard row is Object(item) else { fail("expected object") }
      assert_eq(item.get("ok"), Some(Json(accepted)))
      assert_eq(item.get("revision"), Some(Json(0)))
    }
  }
}

///|
test "strict alternative formats and malformed paths leave a stored region unchanged" {
  let input =
    #|{"regions":{"type":"FeatureCollection","features":[]},"operations":[
    #|{"op":"insert","encoded":{"id":3,"wkt":"POLYGON ((0 0,2 0,2 2,0 2,0 0))"}},
    #|{"op":"replace","encoded":{"id":3.0000000000000001,"wkt":"POLYGON ((4 0,6 0,6 2,4 0))"}},
    #|{"op":"replace","encoded":{"id":3,"wkt":"POINT (4 0)"}},
    #|{"op":"replace","regions":{},"encoded":{"id":3,"wkt":"POINT EMPTY"}},
    #|{"op":"export","format":"wkt","ids":[3,3.0]},
    #|{"op":"query_box","bbox":[5,5,0,0]},
    #|{"op":"nearest","point":[0,0],"k":1.0000000000000001},
    #|{"op":"query_path","points":[[179,0],[-179,0]]},
    #|{"op":"trace_path","points":[[0,0]]},
    #|{"op":"query","point":[1,1]}]}
  guard @json.parse(@workflow.run(input)) is Object(report) &&
    report.get("results") is Some(Array(rows)) else {
    fail("operations")
  }
  assert_eq(rows.length(), 10)
  for i, row in rows {
    guard row is Object(result) else { fail("object") }
    assert_eq(result.get("ok"), Some(Json(i == 0 || i == 9)))
    assert_eq(result.get("revision"), Some(Json(1)))
  }
  guard rows[9] is Object(end) else { fail("query") }
  assert_eq(end.get("hits"), Some(Json([3])))
  assert_eq(report.get("invariant_errors"), Some(Json::array([])))
}

///|
test "preview executes net-zero edits but preserves the live version" {
  let input =
    #|{"regions":{"type":"FeatureCollection","features":[]},"operations":[
    #|{"op":"preview","expected_revision":0,"points":[[1,1]],"changes":[
    #|{"op":"insert","encoded":{"id":4,"wkt":"POLYGON ((0 0,2 0,2 2,0 2,0 0))"}},
    #|{"op":"remove","id":4}]},
    #|{"op":"batch","expected_revision":0,"changes":[
    #|{"op":"insert","encoded":{"id":4,"wkt":"POLYGON ((0 0,2 0,2 2,0 2,0 0))"}},
    #|{"op":"remove","id":4}]},
    #|{"op":"query","point":[1,1]}]}
  guard @json.parse(@workflow.run(input)) is Object(report) &&
    report.get("results")
    is Some(Array([Object(preview), Object(commit), Object(current)])) else {
    fail("unexpected results")
  }
  assert_eq(preview.get("revision"), Some(Json(0)))
  assert_eq(preview.get("projected_revision"), Some(Json(1)))
  assert_eq(commit.get("revision"), Some(Json(1)))
  assert_eq(current.get("hits"), Some(Json::array([])))
}

///|
test "checkpoint at maximum revision rejects a delete, keeping queryability" {
  let input =
    #|{"snapshot":{"type":"MoonGeoSnapshot","format_version":1,"revision":2147483647,
    #|"regions":{"type":"FeatureCollection","features":[{"type":"Feature","properties":null,
    #|"id":4,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]}},
    #|"operations":[{"op":"remove","id":4},{"op":"query","point":[1,1]}]}
  guard @json.parse(@workflow.run(input)) is Object(report) &&
    report.get("results") is Some(Array([Object(rejected), Object(after)])) else {
    fail("results")
  }
  assert_eq(rejected.get("ok"), Some(Json(false)))
  assert_eq(rejected.get("message"), Some(Json("revision exhausted")))
  assert_eq(after.get("hits"), Some(Json([4])))
  assert_eq(after.get("revision"), Some(Json(2147483647)))
}
