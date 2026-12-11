///|
fn service_layer() -> @geo.RegionIndex raise {
  let index = @geo.RegionIndex::new()
  for (id, x) in [(8, 0.0), (-2, 1.0), (20, 10.0)] {
    let poly = @geo.Polygon::new([
      @geo.Point::new(x, 0.0),
      @geo.Point::new(x + 2.0, 0.0),
      @geo.Point::new(x + 2.0, 2.0),
      @geo.Point::new(x, 2.0),
    ])
    index.insert_polygon(id, poly)
  }
  index
}

///|
test "all, unique and priority assignments keep different meanings of overlap" {
  let index = service_layer()
  let samples : Array[Sample] = [
    { id: 999, point: @geo.Point::new(1.5, 0.5), weight: 8.0, },
    { id: 0, point: @geo.Point::new(0.5, 0.5), weight: 4.0, },
    { id: -2, point: @geo.Point::new(-3.0, 0.5), weight: 5.0, },
  ]
  let all = allocate(index, samples)
  assert_eq(all.rows.map(row => row.sample.id), [999, 0, -2])
  assert_eq(all.rows[0].hits, [-2, 8])
  assert_eq(all.rows[0].disposition, Multiple)
  assert_eq(all.totals.map(group => group.weight), [8.0, 12.0, 0.0])
  assert_eq(all.input_weight, 17.0)
  assert_eq(all.unassigned_weight, 5.0)
  assert_eq(all.unmatched, 1)
  assert_eq(all.overlapping, 1)
  let unique = allocate(index, samples, assignment=UniqueOnly)
  assert_eq(unique.ambiguous, 1)
  assert_eq(unique.unassigned_weight, 13.0)
  assert_eq(unique.rows[0].assigned, [])
  let preferred = allocate(index, samples, assignment=Priority([8, -2]))
  assert_eq(preferred.rows[0].assigned, [8])
  assert_eq(preferred.rows[0].disposition, Resolved)
  assert_eq(preferred.totals.map(group => group.weight), [0.0, 12.0, 0.0])
  let unresolved = allocate(index, samples, assignment=Priority([20]))
  assert_eq(unresolved.ambiguous, 1)
  assert_eq(unresolved.rows[0].assigned, [])
  assert_eq(unresolved.rows[1].assigned, [8])
  assert_eq(index.revision(), 3)
}

///|
test "boundary evidence is available even when membership excludes it" {
  let index = service_layer()
  let samples : Array[Sample] = [
    { id: 1, point: @geo.Point::new(1.0, 1.0), weight: 0.0, },
  ]
  let included = allocate(index, samples)
  assert_eq(included.totals[0].boundary_count, 1)
  assert_eq(included.rows[0].assigned, [-2, 8])
  let strict = allocate(index, samples, include_boundary=false)
  assert_eq(strict.rows[0].hits, [8])
  assert_eq(strict.rows[0].boundaries, [-2])
  assert_eq(strict.totals[0].count, 0)
  assert_eq(strict.totals[1].count, 1)
  assert_eq(strict.totals[1].boundary_count, 0)
  assert_true(index.remove(8))
  let next = allocate(index, samples, include_boundary=false)
  assert_eq(next.revision, 4)
  assert_eq(next.unmatched, 1)
  assert_eq(included.rows[0].hits, [-2, 8])
}

///|
test "invalid priority or duplicate points outside all regions cannot be ignored" {
  let index = service_layer()
  for ids in [[], [8, 8], [101]] {
    let failed = try {
      ignore(allocate(index, [], assignment=Priority(ids)))
      false
    } catch {
      InvalidPriority(_) => true
      _ => false
    }
    assert_true(failed)
  }
  let outside : Sample = {
    id: 1,
    point: @geo.Point::new(-3.0, 5.0),
    weight: 1.0,
  }
  let failed = try {
    ignore(allocate(index, [outside, outside]))
    false
  } catch {
    InvalidSample(1, _) => true
    _ => false
  }
  assert_true(failed)
  assert_eq(index.revision(), 3)
}

///|
test "weight errors reject the complete report and do not poison a retry" {
  let index = service_layer()
  let point = @geo.Point::new(1.5, 1.0)
  let overflow = try {
    ignore(
      allocate(index, [
        { id: 1, point, weight: 1.0e308, },
        { id: 2, point, weight: 1.0e308, },
      ]),
    )
    false
  } catch {
    WeightOverflow => true
    _ => false
  }
  assert_true(overflow)
  let negative = try {
    ignore(allocate(index, [{ id: 1, point, weight: -1.0, }]))
    false
  } catch {
    InvalidSample(0, _) => true
    _ => false
  }
  assert_true(negative)
  assert_eq(allocate(index, [{ id: 1, point, weight: 1.5, }]).input_weight, 1.5)
}

///|
test "file inputs reject duplicate, imprecise or clobbered point data" {
  let index = service_layer()
  for
    record in [
      "{\"type\":\"Feature\",\"properties\":null,\"id\":1.0000000000000001,\"geometry\":{\"type\":\"Point\",\"coordinates\":[1,1]}}",
      "{\"type\":\"Feature\",\"properties\":null,\"id\":1,\"moon_geo\":{},\"geometry\":{\"type\":\"Point\",\"coordinates\":[1,1]}}",
      "{\"type\":\"Feature\",\"properties\":null,\"id\":1,\"geometry\":{\"type\":\"Point\",\"coordinates\":[1,1,1]}}",
      "{\"type\":\"Feature\",\"properties\":null,\"id\":1,\"id\":2,\"geometry\":{\"type\":\"Point\",\"coordinates\":[1,1]}}",
      "{\"type\":\"Feature\",\"properties\":null,\"id\":1,\"geometry\":{\"type\":\"Point\",\"coordinates\":[181,1]}}",
    ] {
    let doc = "{\"type\":\"FeatureCollection\",\"features\":[" + record + "]}"
    let failed = try {
      ignore(join_features(index, doc))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}
