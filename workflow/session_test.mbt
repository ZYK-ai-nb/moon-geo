///|
fn live_layer() -> @workflow.Session raise {
  @workflow.Session::open(
    (
      #|{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]}
    ),
  )
}

///|
fn current_layer(layer : @workflow.Session) -> Json raise {
  let result = @json.parse(layer.execute("[{\"op\":\"checkpoint\"}]"))
  guard result is Object(fields) &&
    fields.get("invariant_errors") is Some(Array([])) &&
    fields.get("results") is Some(Array([Object(item)])) &&
    item.get("snapshot") is Some(snapshot) else {
    fail("cannot checkpoint session")
  }
  snapshot
}

///|
test "live layers keep independent revisions, raw IDs and repeatable snapshots" {
  let a = live_layer()
  let b = live_layer()
  let original = current_layer(a)
  let rejected = @json.parse(
    a.execute(
      (
        #|[{"op":"remove","id":1.0000000000000001},{"op":"query","point":[1,1]}]
      ),
    ),
  )
  guard rejected is Object(fields) &&
    fields.get("results") is Some(Array([Object(bad), Object(after)])) else {
    fail("missing results")
  }
  assert_eq(bad.get("ok"), Some(Json(false)))
  assert_eq(after.get("hits"), Some(Json([1])))
  assert_eq(current_layer(a), original)
  let ok = @json.parse(
    a.execute(
      (
        #|[{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":100e-2}]}]
      ),
    ),
  )
  guard ok is Object(report) else { fail("missing report") }
  assert_eq(report.get("revision"), Some(Json(2)))
  let saved = current_layer(a)
  assert_true(saved != original)
  assert_eq(current_layer(b), original)
  let c = @workflow.Session::open(saved.stringify())
  assert_eq(current_layer(c), saved)
  let retried = @json.parse(
    c.execute(
      (
        #|[{"op":"batch","expected_revision":1,"changes":[{"op":"remove","id":1}]},{"op":"query","point":[1,1]}]
      ),
    ),
  )
  guard retried is Object(next) &&
    next.get("results") is Some(Array([Object(conflict), Object(empty)])) else {
    fail("missing conflict")
  }
  assert_eq(conflict.get("ok"), Some(Json(false)))
  assert_true(empty.get("hits") is Some(Array([])))
  assert_eq(current_layer(c), saved)
}

///|
test "live malformed calls do not execute even a valid prefix" {
  let layer = live_layer()
  let before = current_layer(layer)
  for
    input in [
      "[{\"op\":\"remove\",\"id\":1},", "[{\"op\":\"remove\",\"id\":1}] []", "[{\"op\":\"remove\",\"id\":1},{\"op\":\"query\",\"op\":\"remove\"}]",
      "{\"operations\":[{\"op\":\"remove\",\"id\":1}]}",
    ] {
    guard @json.parse(layer.execute(input)) is Object(report) else {
      fail("no report")
    }
    assert_eq(report.get("ok"), Some(Json(false)))
    assert_eq(current_layer(layer), before)
  }
}

///|
test "a rejected second operation keeps a committed first edit across calls" {
  let layer = live_layer()
  let result = @json.parse(
    layer.execute(
      (
        #|[{"op":"remove","id":1},{"op":"remove","id":0.99999999999999999}]
      ),
    ),
  )
  guard result is Object(report) &&
    report.get("results") is Some(Array([Object(first), Object(last)])) else {
    fail("expected two operation results")
  }
  assert_eq(first.get("ok"), Some(Json(true)))
  assert_eq(last.get("ok"), Some(Json(false)))
  assert_eq(last.get("revision"), Some(Json(2)))
  let reopened = @workflow.Session::open(current_layer(layer).stringify())
  let read = @json.parse(
    reopened.execute(
      (
        #|[{"op":"query","point":[1,1]}]
      ),
    ),
  )
  guard read is Object(reply) &&
    reply.get("results") is Some(Array([Object(row)])) else {
    fail("query after reload")
  }
  assert_eq(row.get("revision"), Some(Json(2)))
  assert_true(row.get("hits") is Some(Array([])))
}

///|
test "neither an initial layer nor a snapshot may open with a rounded id" {
  let bad =
    #|{"type":"FeatureCollection","features":[{"type":"Feature","id":1.0000000000000001,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,0]]]}}]}
  let prefix =
    #|{"type":"MoonGeoSnapshot","format_version":1,"revision":3,"regions":
  for raw in [bad, prefix + bad + "}"] {
    let rejected = try {
      ignore(@workflow.Session::open(raw))
      false
    } catch {
      _ => true
    }
    assert_true(rejected)
  }
}
