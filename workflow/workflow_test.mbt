///|
test "a non-integral token must never delete an existing area" {
  for
    (id, token) in [
      (1, "1.0000000000000001"),
      (1, "0.99999999999999999"),
      (0, "1e-400"),
      (0, "-1e-400"),
      (-1, "-1.0000000000000001"),
      (2147483647, "2147483647.0000001"),
      (-2147483648, "-2147483648.0000001"),
    ] {
    let request =
      $|{"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":\{id},
      $|"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]},
      $|"operations":[{"op":"remove","id":\{token}},{"op":"query","point":[0.5,1]},
      $|{"op":"remove","id":\{id}},{"op":"query","point":[0.5,1]}]}
    guard @json.parse(@workflow.run(request)) is Object(report) else {
      fail("report")
    }
    guard report.get("results") is Some(Array(items)) else { fail("results") }
    guard items[0] is Object(rejected) &&
      items[1] is Object(kept) &&
      items[2] is Object(removed) &&
      items[3] is Object(final_query) else {
      fail("operations")
    }
    assert_eq(rejected.get("ok"), Some(Json(false)))
    assert_eq(rejected.get("revision"), Some(Json(1)))
    assert_eq(kept.get("hits"), Some(Json([id])))
    assert_eq(kept.get("revision"), Some(Json(1)))
    assert_eq(removed.get("changed"), Some(Json(true)))
    assert_eq(final_query.get("hits"), Some(Json::array([])))
    assert_eq(report.get("revision"), Some(Json(2)))
    assert_eq(report.get("invariant_errors"), Some(Json::array([])))
  }
}

///|
test "initial import and nested feature edits preserve raw numeric tokens" {
  let bad =
    #|{"type":"FeatureCollection","features":[{"type":"Feature","id":1.0000000000000001,
    #|"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,1],[0,0]]]}}]}
  let initial = "{\"regions\":\{bad},\"operations\":[]}"
  guard @json.parse(@workflow.run(initial)) is Object(top) else {
    fail("initial")
  }
  assert_eq(top.get("ok"), Some(Json(false)))
  assert_true(top.get("results") is None)
  let request =
    $|{"regions":{"type":"FeatureCollection","features":[]},"operations":[
    $|{"op":"insert","regions":\{bad}},{"op":"replace","regions":\{bad}},
    $|{"op":"query","point":[0.5,0.5]}]}
  guard @json.parse(@workflow.run(request)) is Object(report) else {
    fail("report")
  }
  guard report.get("results") is Some(Array(items)) else { fail("results") }
  for i in 0..<2 {
    guard items[i] is Object(item) else { fail("edit") }
    assert_eq(item.get("ok"), Some(Json(false)))
    assert_eq(
      item.get("message"),
      Some(Json("fractional feature ids are unsupported")),
    )
  }
  guard items[2] is Object(query) else { fail("query") }
  assert_eq(query.get("hits"), Some(Json::array([])))
  assert_eq(report.get("revision"), Some(Json(0)))
}

///|
test "request duplicate keys cannot silently replace regions" {
  let result = @json.parse(
    @workflow.run("{\"regions\":{},\"regions\":{},\"operations\":[]}"),
  )
  guard result is Object(fields) else { fail("expected object") }
  assert_eq(fields.get("ok"), Some(Json(false)))
  assert_eq(fields.get("message"), Some(Json("duplicate JSON object key")))
}

///|
test "malformed requests fail before region loading" {
  for input in ["{", "{\"regions\": [1, 2}", "null {}"] {
    let result = @json.parse(@workflow.run(input))
    guard result is Object(fields) else { fail("expected object") }
    assert_eq(fields.get("ok"), Some(Json(false)))
    assert_eq(fields.get("message"), Some(Json("invalid JSON")))
    assert_eq(fields.get("results"), None)
  }
}

///|
test "bad operations preserve version and allow subsequent query" {
  let request =
    #| {"regions":{"type":"FeatureCollection","features":[]},"operations":[
    #| {"op":"unknown"},{"op":"remove","id":0.5},
    #| {"op":"query","point":[0,0],"include_boundary":"yes"},
    #| {"op":"query","point":[0,0]}]}
  let result = @json.parse(@workflow.run(request))
  guard result is Object(fields) else { fail("expected object") }
  assert_eq(fields.get("revision"), Some(Json(0)))
  guard fields.get("results") is Some(Array(items)) else { fail("results") }
  assert_eq(items.length(), 4)
  for i in 0..<3 {
    guard items[i] is Object(operation) else { fail("operation") }
    assert_eq(operation.get("ok"), Some(Json(false)))
    assert_eq(operation.get("revision"), Some(Json(0)))
    let messages = [
      "unknown operation", "expected integer", "include_boundary must be boolean",
    ]
    assert_eq(operation.get("message"), Some(Json(messages[i])))
  }
  guard items[3] is Object(last) else { fail("query") }
  assert_eq(last.get("ok"), Some(Json(true)))
  let empty : Array[Int32] = []
  assert_eq(last.get("hits"), Some(Json(empty)))
}

///|
test "workflow distinguishes identical boundary edges in separate components" {
  let request =
    #| {"regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":9,"properties":null,
    #| "geometry":{"type":"MultiPolygon","coordinates":[[[[0,0],[1,0],[1,1],[0,1],[0,0]]],[[[3,0],[4,0],[4,1],[3,1],[3,0]]]]}}]},
    #| "operations":[{"op":"query","point":[0,0.5]},{"op":"query","point":[3,0.5]},
    #| {"op":"query","point":[2,0.5]},{"op":"query","point":[3,0.5],"include_boundary":false}]}
  guard @json.parse(@workflow.run(request)) is Object(fields) else {
    fail("report")
  }
  guard fields.get("results") is Some(Array(items)) else { fail("results") }
  for i in 0..<4 {
    guard items[i] is Object(result) else { fail("query") }
    guard result.get("decisions") is Some(Array(decisions)) else {
      fail("decisions")
    }
    guard decisions[0] is Object(decision) else { fail("decision") }
    if i == 2 {
      assert_eq(decision.get("component"), Some(Json::null()))
      assert_eq(decision.get("boundary"), Some(Json::null()))
      assert_eq(decision.get("location"), Some(Json("Outside")))
    } else {
      assert_eq(
        decision.get("component"),
        Some(Json(if i == 0 { 0 } else { 1 })),
      )
      assert_eq(decision.get("location"), Some(Json("OnBoundary")))
      guard decision.get("boundary") is Some(Object(boundary)) else {
        fail("boundary")
      }
      assert_eq(boundary.get("ring"), Some(Json(0)))
      assert_eq(boundary.get("edge"), Some(Json(3)))
    }
    if i == 0 || i == 1 {
      assert_eq(result.get("hits"), Some(Json([9])))
    } else {
      let empty : Array[Int32] = []
      assert_eq(result.get("hits"), Some(Json(empty)))
    }
  }
}

///|
test "workflow preserves useful input error messages" {
  let request =
    #| {"regions":{"type":"FeatureCollection","features":[]},"operations":[
    #| {"op":"insert","regions":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":null,"geometry":{"type":"Point","coordinates":[0,0]}}]}},
    #| {"op":"query","point":[190,0]}]}
  guard @json.parse(@workflow.run(request)) is Object(fields) else {
    fail("report")
  }
  guard fields.get("results") is Some(Array(items)) else { fail("results") }
  let messages = [
    "only Polygon and MultiPolygon are supported", "point outside longitude/latitude bounds",
  ]
  for i in 0..<2 {
    guard items[i] is Object(result) else { fail("result") }
    assert_eq(result.get("ok"), Some(Json(false)))
    assert_eq(result.get("revision"), Some(Json(0)))
    assert_eq(result.get("message"), Some(Json(messages[i])))
  }
}
