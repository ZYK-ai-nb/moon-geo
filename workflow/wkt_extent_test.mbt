///|
test "WKT writes respect unrounded longitude and latitude limits before commit" {
  let prefix =
    #|{"regions":{"type":"FeatureCollection","features":[]},"operations":[{"op":"insert","encoded":{"id":1,"wkt":"POLYGON ((178 88,
  let suffix =
    #|,178 89,178 88))"}},{"op":"query","point":[179,89]}]}
  for
    (xy, valid) in [
      ("+180.00000000000000001 90", false),
      ("+.18000000000000000001e3 90", false),
      ("180 +90.000000000000001", false),
      ("180 .9000000000000000001E2", false),
      ("+180 90", true),
      ("+1.8E2 .90e2", true),
      ("179.999999999999999999 89.99999999999999999", true),
    ] {
    guard @json.parse(@workflow.run(prefix + xy + suffix)) is Object(report) &&
      report.get("results") is Some(Array([Object(write), Object(check)])) else {
      fail(xy)
    }
    assert_eq(write.get("ok"), Some(Json(valid)), msg=xy)
    assert_eq(check.get("revision"), Some(Json(if valid { 1 } else { 0 })))
    assert_eq(
      check.get("hits"),
      Some(if valid { Json([1]) } else { Json::array([]) }),
    )
  }
}
