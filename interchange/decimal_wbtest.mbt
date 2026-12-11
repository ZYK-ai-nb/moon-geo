///|
test "text coordinates must not silently collapse a nonzero value into zero" {
  for token in ["-1e-400", "+1E-400", ".0001e-396", "2e-324", "-0.00001E-998"] {
    assert_true(invalid_text("POINT (\{token} 0)"), msg=token)
    assert_true(invalid_text("POINT (0 \{token})"), msg=token)
  }
  let zero = parse_wkt("POINT (-0.00e-400 +.00e-120)").as_point()
  assert_eq(zero.x(), 0.0)
  assert_eq(zero.y(), 0.0)
  let tiny = parse_wkt("POINT (-5e-324 5e-324)").as_point()
  assert_true(tiny.x() < 0.0 && tiny.y() > 0.0)
}

///|
test "tiny nonzero final ordinates cannot close a WKT ring on import" {
  let open = "POLYGON ((0 0, 8 0, 8 2, 0 2, 0 -1e-400))"
  assert_true(invalid_text(open))
  let table = "1\tPOLYGON ((0 0, 1 0, 1 1, 0 0))\n2\t" + open
  let refused = try {
    ignore(parse_region_rows(table, format=Wkt))
    false
  } catch {
    InvalidRow(2, _) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "lon-lat WKT checks each signed token without restricting plain planar input" {
  for
    text in [
      "POINT (-180.00000000000000000001 0)", "POINT (+.18000000000000000001e3 0)",
      "MULTIPOINT (0 0, 1 -90.000000000000001)", "GEOMETRYCOLLECTION (LINESTRING (0 0,1 1),POINT (0 +.90000000000000001e2))",
      "POINT (1000 2000)",
    ] {
    ignore(parse_wkt(text))
    let refused = try {
      ignore(parse_lonlat_wkt(text))
      false
    } catch {
      InvalidGeometry(_) => true
    }
    assert_true(refused, msg=text)
  }
  let boundary = parse_lonlat_wkt("POINT (-.180E3 +090.e0)").as_point()
  assert_eq(boundary.x(), -180.0)
  assert_eq(boundary.y(), 90.0)
}
