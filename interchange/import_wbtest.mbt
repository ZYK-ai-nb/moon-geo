///|
test "PostGIS XY vectors agree across EWKT and both binary orders" {
  let little = "0101000020E6100000000000000000F03F00000000000004C0"
  let big = "0020000001000010E63FF0000000000000C004000000000000"
  let tagged = parse_ewkt("srid=4326;POINT (1 -2.5)")
  assert_eq(to_hex_ewkb(tagged), little)
  assert_eq(to_hex_ewkb(tagged, big_endian=true), big)
  assert_eq(parse_hex_ewkb(little).srid(), 4326)
  assert_eq(to_ewkt(parse_hex_ewkb(big)), to_ewkt(tagged))
  let plain = tagged.geometry(expected_srid=4326)
  assert_eq(plain.as_point().x(), 1.0)
  assert_true(
    try {
      ignore(tagged.geometry(expected_srid=3857))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(parse_ewkb(to_wkb(plain)))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(parse_wkb(to_ewkb(tagged)))
      false
    } catch {
      _ => true
    },
  )
}

///|
test "SRID inheritance, nested conflict and dimensional flags" {
  let outer = "0107000020E610000001000000"
  let point = "3FF0000000000000C004000000000000"
  let explicit = parse_hex_ewkb(outer + "0020000001000010E6" + point)
  let inherited = parse_hex_ewkb(outer + "0000000001" + point)
  assert_eq(to_ewkt(explicit), to_ewkt(inherited))
  for
    bad in [
      outer + "002000000100000F11" + point,
      "01010000A0E6100000" + point,
      "0101000060E6100000" + point,
      "0101000020FFFFFFFF" + point,
      "0101000020E610",
    ] {
    assert_true(
      try {
        ignore(parse_hex_ewkb(bad))
        false
      } catch {
        _ => true
      },
    )
  }
  for
    bad in [
      "POINT EMPTY", "SRID=-1;POINT EMPTY", "SRID=1.0;POINT EMPTY", "SRID=2147483648;POINT EMPTY",
      "SRID=;POINT EMPTY", "SRID=1;SRID=2;POINT EMPTY", "SRID=1;POINT Z (1 2 3)",
    ] {
    assert_true(
      try {
        ignore(parse_ewkt(bad))
        false
      } catch {
        _ => true
      },
    )
  }
}

///|
test "rows reject fractional keys, duplicates, residual fields and partial final records" {
  let shape = "POLYGON ((0 0,2 0,2 2,0 2,0 0))"
  let first = "1\t" + shape + "\n"
  for
    bad in [
      "",
      "1",
      "1\t",
      "1\tPOINT (1 2)",
      "1\tPOLYGON EMPTY",
      first + "\n",
      first + "01\t" + shape,
      first + "2\tPOLYGON ((0 0,2 0,2 2,0 2,0 0)",
      "1.0000000000000001\t" + shape,
      "1e-400\t" + shape,
      "2147483648\t" + shape,
      "-2147483649\t" + shape,
      "1\t" + shape + "\r",
      "1\t" + shape + "\tother",
    ] {
    assert_true(
      try {
        ignore(parse_region_rows(bad, format=Wkt))
        false
      } catch {
        _ => true
      },
    )
  }
  let id_bounds = parse_region_rows(
    "-2147483648\t" + shape + "\r\n2147483647\t" + shape,
    format=Wkt,
  )
  assert_eq(id_bounds.length(), 2)
  assert_true(id_bounds.find(2147483647) is Some(_))
  let binary = id_bounds.encode(format=HexWkb)
  let restored = parse_region_rows(binary, format=HexWkb)
  assert_eq(restored.encode(format=Wkt), id_bounds.encode(format=Wkt))
  restored.entries().clear()
  assert_eq(restored.length(), 2)
  assert_eq(
    restored.build_index().query_point(@geo.Point::new(1.0, 1.0)).hits,
    [-2147483648, 2147483647],
  )
}

///|
test "bulk insert and replace are atomic on conflict and support valid retry" {
  let a = parse_wkt("POLYGON ((0 0,2 0,2 2,0 2,0 0))")
  let b = parse_wkt("POLYGON ((8 0,10 0,10 2,8 2,8 0))")
  let index = region_rows([(1, a)]).build_index()
  let left = @geo.Point::new(1.0, 1.0)
  let right = @geo.Point::new(9.0, 1.0)
  let insert = region_rows([(2, b), (1, b)])
  let replace = region_rows([(1, b), (2, a)])
  assert_true(
    try {
      ignore(insert.apply(index, mode=InsertOnly, expected_revision=1))
      false
    } catch {
      RejectedRow(2, 1, _) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(replace.apply(index, mode=ReplaceOnly, expected_revision=1))
      false
    } catch {
      RejectedRow(2, 2, _) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(replace.apply(index, mode=ReplaceOnly, expected_revision=0))
      false
    } catch {
      StaleRevision(0, 1) => true
      _ => false
    },
  )
  assert_eq(index.revision(), 1)
  assert_eq(index.query_point(left).hits, [1])
  assert_eq(index.query_point(right).hits, [])
  let retry = region_rows([(1, b)])
  assert_eq(retry.apply(index, mode=ReplaceOnly, expected_revision=1), 2)
  assert_eq(index.query_point(left).hits, [])
  assert_eq(index.query_point(right).hits, [1])
  assert_eq(index.validate(), [])
}
