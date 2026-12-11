///|
test "batch rejects imprecise ids and stale revisions before a valid retry" {
  let request =
    #|{"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,
    #|"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]},
    #|"operations":[
    #|{"op":"batch","expected_revision":1.0000000000000001,"changes":[{"op":"remove","id":1}]},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1.0000000000000001}]},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1},{"op":"remove","id":20}]},
    #|{"op":"query","point":[1,1]},
    #|{"op":"batch","expected_revision":100e-2,"changes":[{"op":"remove","id":1.0}]},
    #|{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1}]},
    #|{"op":"query","point":[1,1]}]}
  guard @json.parse(@workflow.run(request)) is Object(report) else {
    fail("report")
  }
  guard report.get("results") is Some(Array(items)) else { fail("results") }
  assert_eq(items.length(), 7)
  for i in 0..<3 {
    guard items[i] is Object(item) else { fail("edit") }
    assert_eq(item.get("ok"), Some(Json(false)))
    assert_eq(item.get("revision"), Some(Json(1)))
    if i == 0 {
      assert_true(item.get("failed_change") is None)
    } else {
      assert_eq(item.get("failed_change"), Some(Json(i - 1)))
    }
  }
  guard items[3] is Object(kept) &&
    items[4] is Object(commit) &&
    items[5] is Object(stale) &&
    items[6] is Object(after) else {
    fail("results")
  }
  assert_eq(kept.get("hits"), Some(Json([1])))
  assert_eq(commit.get("ok"), Some(Json(true)))
  assert_eq(commit.get("applied"), Some(Json(1)))
  assert_eq(stale.get("ok"), Some(Json(false)))
  assert_eq(
    stale.get("message"),
    Some(Json("revision conflict: expected 1, current 2")),
  )
  assert_eq(after.get("hits"), Some(Json::array([])))
  assert_eq(report.get("revision"), Some(Json(2)))
  assert_eq(report.get("invariant_errors"), Some(Json::array([])))
}

///|
test "batch rejects empty, malformed or nested changes without consuming a revision" {
  let request =
    #|{"regions":{"type":"FeatureCollection","features":[]},"operations":[
    #|{"op":"batch","changes":[]},
    #|{"op":"batch","expected_revision":0,"changes":[]},
    #|{"op":"batch","expected_revision":0,"changes":true},
    #|{"op":"batch","expected_revision":0,"changes":[{"op":"query","point":[0,0]}]},
    #|{"op":"batch","expected_revision":0,"changes":[{"op":"batch","changes":[]}]},
    #|{"op":"batch","expected_revision":0,"changes":[{"op":"insert","regions":{"type":"FeatureCollection","features":[
    #|{"type":"Feature","id":1e-400,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]}}]}]}
  guard @json.parse(@workflow.run(request)) is Object(report) else {
    fail("report")
  }
  guard report.get("results") is Some(Array(items)) else { fail("results") }
  assert_eq(items.length(), 6)
  for i, result in items {
    guard result is Object(item) else { fail("edit") }
    assert_eq(item.get("ok"), Some(Json(false)))
    assert_eq(item.get("revision"), Some(Json(0)))
    if i >= 3 {
      assert_eq(item.get("failed_change"), Some(Json(0)))
    }
  }
  assert_eq(report.get("revision"), Some(Json(0)))
  assert_eq(report.get("invariant_errors"), Some(Json::array([])))
}
