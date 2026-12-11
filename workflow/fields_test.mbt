///|
test "misplaced write fields cannot retarget an edit or bypass a version guard" {
  let request =
    #|{"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,
    #|"properties":{"id":1.5,"expected_revision":9},"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]},
    #|"operations":[
    #|{"op":"remove","id":1,"expected_revision":0},
    #|{"op":"remove","id":1,"regions":{}},
    #|{"op":"replace","id":1.0000000000000001,"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,
    #|"properties":null,"geometry":{"type":"Polygon","coordinates":[[[5,0],[7,0],[7,2],[5,2],[5,0]]]}}]}},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1},{"op":"insert","id":2,"regions":{}}]},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1,"expected_revision":0}]},
    #|{"op":"batch","expected_revision":1,"id":2,"changes":[{"op":"remove","id":1}]},
    #|{"op":"query","point":[1,1],"include_boundry":false},
    #|{"op":"query","point":[1,1]},{"op":"query","point":[6,1]},
    #|{"op":"remove","id":1},{"op":"query","point":[1,1]}]}
  guard @json.parse(@workflow.run(request)) is Object(report) &&
    report.get("results") is Some(Array(items)) else {
    fail("report")
  }
  for i in 0..<7 {
    guard items[i] is Object(rejected) else { fail("operation") }
    assert_eq(rejected.get("ok"), Some(Json(false)))
    assert_eq(rejected.get("revision"), Some(Json(1)))
    if i == 3 || i == 4 {
      assert_eq(rejected.get("failed_change"), Some(Json(4 - i)))
    }
  }
  guard items[7] is Object(original) &&
    items[8] is Object(other) &&
    items[9] is Object(removed) &&
    items[10] is Object(after) else {
    fail("queries")
  }
  assert_eq(original.get("hits"), Some(Json([1])))
  assert_eq(other.get("hits"), Some(Json::array([])))
  assert_eq(removed.get("changed"), Some(Json(true)))
  assert_eq(after.get("hits"), Some(Json::array([])))
  assert_eq(report.get("revision"), Some(Json(2)))
  assert_eq(report.get("invariant_errors"), Some(Json::array([])))
}

///|
test "a revision guard at request level is never silently ignored" {
  let request =
    #|{"expected_revision":42,"regions":{"type":"FeatureCollection","features":[]},"operations":[]}
  guard @json.parse(@workflow.run(request)) is Object(report) else {
    fail("report")
  }
  assert_eq(report.get("ok"), Some(Json(false)))
  assert_eq(report.get("results"), None)
}
