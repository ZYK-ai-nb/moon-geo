///|
fn invalid_text(text : String) -> Bool {
  try {
    ignore(parse_wkt(text))
    false
  } catch {
    InvalidGeometry(_) => true
  }
}

///|
fn invalid_hex(text : String) -> Bool {
  try {
    ignore(parse_hex_wkb(text))
    false
  } catch {
    InvalidGeometry(_) => true
  }
}

///|
test "XY lexical forms, whitespace and binary64 round trip" {
  let p = parse_wkt("  pOiNt ( +.5\t-12.e-1 ) \n").as_point()
  assert_eq(p.x(), 0.5)
  assert_eq(p.y(), -1.2)
  for
    text in [
      "POINT (1.0000000000000002 -9.999999999999998e99)", "POINT (5e-324 2.2250738585072014e-308)",
      "POINT (1.2345678901234567e-156 -0.125)",
    ] {
    let g = parse_wkt(text)
    let q = g.as_point()
    assert_eq(parse_wkt(to_wkt(g)).as_point(), q)
    assert_eq(parse_wkb(to_wkb(g)).as_point(), q)
    assert_eq(parse_wkb(to_wkb(g, big_endian=true)).as_point(), q)
  }
}

///|
test "geometry family, typed empties and component order survive both codecs" {
  for
    text in [
      "POINT EMPTY", "LINESTRING EMPTY", "POLYGON EMPTY", "MULTIPOINT EMPTY", "MULTILINESTRING EMPTY",
      "MULTIPOLYGON EMPTY", "GEOMETRYCOLLECTION EMPTY", "MULTIPOINT (1 2,-3 4,5 6)",
      "MULTIPOINT (EMPTY,(1 2),(3 4))", "MULTILINESTRING ((0 0,1 1,3 3),EMPTY)",
      "MULTIPOLYGON (EMPTY,((0 0,2 0,2 2,0 2,0 0)))", "GEOMETRYCOLLECTION (POINT (0 1),GEOMETRYCOLLECTION (LINESTRING (1 1, 2 2),POLYGON EMPTY))",
    ] {
    let g = parse_wkt(text)
    let canonical = to_wkt(g)
    assert_eq(to_wkt(parse_wkt(canonical)), canonical)
    for big in [false, true] {
      let bytes = to_wkb(g, big_endian=big)
      assert_eq(bytes.length(), g.wkb_size())
      assert_eq(to_wkt(parse_wkb(bytes)), canonical)
      assert_eq(to_wkt(parse_hex_wkb(to_hex_wkb(g, big_endian=big))), canonical)
    }
  }
  let empties = parse_wkt("GEOMETRYCOLLECTION (POINT EMPTY,POLYGON EMPTY)")
  assert_true(empties.is_empty())
  assert_eq(empties.members().length(), 2)
  assert_eq(empties.members()[0].kind(), Point)
}

///|
test "syntax rejects suffixes, missing ordinates, unsupported dimensions and invalid topology" {
  for
    value in [
      "", "SRID=4326;POINT (1 2)", "POINT Z EMPTY", "POINTM (1 2 3)", "POINT (1 2 3)",
      "POINT (1-2)", "POINT (1 2e)", "POINT (1e+ 0)", "POINT (1,2)", "POINT (NaN 1)",
      "POINT (Infinity 0)", "POINT (1e102 0)", "POINT (1 2) POINT EMPTY", "POINT (1 2);",
      "POINT EMPTYx", "POINT (x 2)", "POINT (.)", "POINT (+ 1)", "POINT ()", "LINESTRING (0 0)",
      "LINESTRING (1 2,)", "POLYGON ((0 0,1 0,1 1,0 1))", "POLYGON ((0 0,1 1,0 1,1 0,0 0))",
      "POLYGON ((0 0,1 0,1 1,0 0),(2 2,3 2,2 3,2 2))", "MULTIPOLYGON (((0 0,1 0,1 1,0 0)),((0 0,1 0,1 1,0 0)))",
      "MULTIPOINT (1 2,(3 4))", "GEOMETRYCOLLECTION ()", "POLYGON (EMPTY)", "GEOMETRYCOLLECTION (POINT (0 0),LINESTRING (0 0,1 1)",
    ] {
    assert_true(invalid_text(value))
  }
}

///|
test "explicit closure, holes and multipart region queries" {
  let text = "MULTIPOLYGON (((0 0,8 0,8 8,0 8,0 0),(2 2,2 6,6 6,6 2,2 2)),((10 0,12 0,12 2,10 2,10 0)))"
  let g = parse_hex_wkb(to_hex_wkb(parse_wkt(text), big_endian=true))
  let index = @geo.RegionIndex::new()
  index.insert(-7, g.as_region())
  assert_eq(index.query_point(@geo.Point::new(1.0, 1.0)).hits, [-7])
  assert_eq(index.query_point(@geo.Point::new(4.0, 4.0)).hits, [])
  assert_eq(index.query_point(@geo.Point::new(11.0, 1.0)).hits, [-7])
  assert_eq(index.query_point(@geo.Point::new(9.0, 1.0)).hits, [])
  assert_eq(
    index.query_point(@geo.Point::new(2.0, 4.0), include_boundary=false).hits,
    [],
  )
  assert_eq(to_wkt(from_region(g.as_region())), to_wkt(g))
  assert_eq(index.validate(), [])
}

///|
test "bad binary records, truncation at every byte and spurious suffix" {
  let g = parse_wkt(
    "GEOMETRYCOLLECTION (POINT EMPTY,POLYGON ((0 0,1 0,1 1,0 0)))",
  )
  let hex = to_hex_wkb(g)
  for i in 0..<hex.length() {
    assert_true(invalid_hex(hex[:i].to_owned()))
  }
  for
    bad in [
      hex + "00",
      "02" + hex[2:].to_owned(),
      "01FF",
      "zz",
      "01FFffFFFF",
      "0102000000ffffffff",
      "010700000000400000",
      "010300000000000001",
      "0101000000000000000000F87F0000000000000000",
      "0101000000000000000000F07F0000000000000000",
      "01020000000100000000000000000000000000000000000000",
      "010400000001000000010200000000000000",
      "0101000020E6100000000000000000F03F00000000000004C0",
      "01E9030000000000000000000000000000000000000000000000000000",
    ] {
    assert_true(invalid_hex(bad))
  }
}

///|
test "mixed endian children and a canonical empty point" {
  let little = "0101000000000000000000F03F00000000000004C0"
  let big = "00000000013FF0000000000000C004000000000000"
  let parsed = parse_hex_wkb("010400000002000000" + little + big)
  assert_eq(parsed.members()[0].as_point(), parsed.members()[1].as_point())
  assert_eq(to_hex_wkb(parsed.members()[0], big_endian=true), big)
  assert_eq(to_hex_wkb(parsed.members()[1]), little)
  assert_eq(
    to_hex_wkb(empty(Point)),
    "0101000000000000000000F87F000000000000F87F",
  )
}

///|
test "limits apply to nested input and output" {
  let valid = "GEOMETRYCOLLECTION (".repeat(31) + "POINT (0 1)" + ")".repeat(31)
  let g = parse_wkt(valid)
  assert_true(invalid_text("GEOMETRYCOLLECTION (" + valid + ")"))
  assert_true(invalid_hex("010700000001000000" + to_hex_wkb(g)))
  let rejected = try {
    ignore(collection(GeometryCollection, [g]))
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  assert_true(invalid_text("POINT (" + "1".repeat(257) + " 2)"))
  assert_true(invalid_text("POLYGON ((" + "0 0,".repeat(8192) + "0 0))"))
}

///|
test "no array alias and no extraction from an incompatible or empty value" {
  let points = [@geo.Point::new(0.0, 0.0), @geo.Point::new(1.0, 1.0)]
  let line = from_line(points)
  points.clear()
  line.as_line().clear()
  assert_eq(line.as_line().length(), 2)
  let items = [line]
  let group = collection(MultiLineString, items)
  items.clear()
  group.members().clear()
  assert_eq(group.members().length(), 1)
  assert_true(
    try {
      ignore(collection(MultiPolygon, [line]))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(empty(Point).as_point())
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(group.as_region())
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(parse_wkt("MULTIPOLYGON (EMPTY)").as_region())
      false
    } catch {
      _ => true
    },
  )
}
