///|
test "unrepresentable ordinates cannot turn outside points into boundary hits or replace regions" {
  let text =
    #|{"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]},"operations":[
    #|{"op":"query","point":[-1e-400,1]},
    #|{"op":"join","points":{"type":"FeatureCollection","features":[{"type":"Feature","id":2,"properties":null,"geometry":{"type":"Point","coordinates":[1,-1e-400]}}]}},
    #|{"op":"replace","regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[8,0],[8,2],[0,2],[1e-400,0]]]}}]}},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1},{"op":"insert","encoded":{"id":9,"wkt":"POLYGON ((0 0, 8 0, 8 2, 0 2, 0 -1e-400))"}}]},
    #|{"op":"query","point":[-0e-400,1]},
    #|{"op":"query","point":[-5e-324,1]},
    #|{"op":"query","point":[7,1]}]}
  guard @json.parse(@workflow.run(text)) is Object(report) &&
    report.get("results") is Some(Array(rows)) else {
    fail("operation results")
  }
  for i in 0..<4 {
    guard rows[i] is Object(item) else { fail("operation") }
    assert_eq(item.get("ok"), Some(Json(false)), msg="operation \{i}")
    assert_eq(item.get("revision"), Some(Json(1)))
  }
  guard rows[3] is Object(batch) &&
    rows[4] is Object(edge) &&
    rows[5] is Object(outside) &&
    rows[6] is Object(distant) else {
    fail("remaining operations")
  }
  assert_eq(batch.get("failed_change"), Some(Json(1)))
  assert_eq(edge.get("hits"), Some(Json([1])))
  assert_eq(outside.get("hits"), Some(Json::array([])))
  assert_eq(distant.get("hits"), Some(Json::array([])))
  assert_eq(report.get("invariant_errors"), Some(Json::array([])))
}

///|
test "longitude and latitude bounds use the source side of a rounded limit" {
  let cases = [
    ("180.000000000000001", "0", false),
    ("-1800000000000000001e-16", "0", false),
    ("0", "-90.000000000000000001", false),
    ("0", "9.000000000000000001E1", false),
    ("-179.999999999999999999", "89.999999999999999999", true),
    ("0.001800e5", "-0.090e3", true),
    ("-18e1", "90.0000", true),
    ("-5e-324", "0e-99999", true),
  ]
  for (x, y, expected) in cases {
    let text =
      $|{"regions":{"type":"FeatureCollection","features":[]},"operations":[{"op":"query","point":[\{x},\{y}]}]}
    guard @json.parse(@workflow.run(text)) is Object(report) &&
      report.get("results") is Some(Array([Object(row)])) else {
      fail("missing result")
    }
    assert_eq(row.get("ok"), Some(Json(expected)), msg=text)
  }
}
