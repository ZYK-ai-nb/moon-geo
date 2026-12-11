///|
fn batch_box(x : Double) -> MultiPolygon raise GeoError {
  MultiPolygon::from_polygon(Polygon::new(square(x, 0.0, 1.0)))
}

///|
test "single edits and batches cannot wrap an exhausted revision" {
  let index = RegionIndex::new()
  let shape = batch_box(0.0)
  index.revision = 2147483646
  index.insert(7, shape)
  let other = batch_box(5.0)
  let saved = index.stats()
  assert_false(index.remove(7))
  assert_true(
    try {
      index.insert(8, other)
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(index.replace(7, other))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(index.apply_batch([Remove(7)], expected_revision=2147483647))
      false
    } catch {
      InvalidBatch(_) => true
      _ => false
    },
  )
  assert_eq(index.revision(), 2147483647)
  assert_eq(index.query_point(tp(0.5, 0.5)).hits, [7])
  assert_eq(index.query_point(tp(5.5, 0.5)).hits, [])
  assert_eq(index.stats(), saved)
  assert_eq(index.validate(), [])
}

///|
test "batch moves a region and hands another ID to the original area atomically" {
  let index = RegionIndex::new()
  let a = batch_box(0.0)
  let b = batch_box(10.0)
  index.insert(1, a)
  let version = index.apply_batch(
    [Replace(1, b), Insert(2, a), Remove(1), Insert(1, b)],
    expected_revision=1,
  )
  assert_eq(version, 2)
  assert_eq(index.length(), 2)
  assert_eq(index.query_point(tp(0.5, 0.5)).hits, [2])
  assert_eq(index.query_point(tp(10.5, 0.5)).hits, [1])
  assert_eq(index.validate(), [])
  let stale = try {
    ignore(index.apply_batch([Remove(1)], expected_revision=1))
    false
  } catch {
    RevisionConflict(1, 2) => true
    _ => false
  }
  assert_true(stale)
  assert_eq(index.query_point(tp(10.5, 0.5)).hits, [1])
  assert_eq(index.revision(), 2)
}

///|
test "deep tree condenses and splits in a discarded batch do not leak" {
  let index = RegionIndex::new(capacity=4)
  let changes : Array[RegionChange] = []
  for id in 0..<64 {
    index.insert(id, batch_box(id.to_double() * 2.0))
    changes.push(Remove(id))
  }
  let before = index.stats()
  assert_true(before.height >= 3)
  for id in 0..<32 {
    changes.push(Insert(id, batch_box(-100.0 + id.to_double() * 2.0)))
  }
  changes.push(Insert(2, batch_box(300.0)))
  let rejected = try {
    ignore(index.apply_batch(changes, expected_revision=64))
    false
  } catch {
    ChangeRejected(96, "duplicate feature id: 2") => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(index.stats(), before)
  assert_eq(index.revision(), 64)
  assert_eq(index.validate(), [])
  for id in 0..<64 {
    assert_eq(index.query_point(tp(id.to_double() * 2.0 + 0.5, 0.5)).hits, [id])
  }
  assert_eq(index.query_point(tp(-99.5, 0.5)).hits, [])
  ignore(changes.pop())
  assert_eq(index.apply_batch(changes, expected_revision=64), 65)
  assert_eq(index.validate(), [])
  assert_eq(index.length(), 32)
  assert_eq(index.query_point(tp(-99.5, 0.5)).hits, [0])
  assert_eq(index.query_point(tp(0.5, 0.5)).hits, [])
  assert_true(index.stats().condenses > before.condenses)
}

///|
test "empty batches, missing edit targets and empty geometry cannot partially commit" {
  let index = RegionIndex::new()
  let area = batch_box(0.0)
  index.insert(1, area)
  let cases : Array[Array[RegionChange]] = [
    [],
    [Remove(1), Remove(1)],
    [Remove(1), Replace(1, area)],
    [Insert(2, area), Replace(1, MultiPolygon::new([]))],
  ]
  for edits in cases {
    let rejected = try {
      ignore(index.apply_batch(edits, expected_revision=1))
      false
    } catch {
      InvalidBatch(_) => edits.is_empty()
      ChangeRejected(1, _) => !edits.is_empty()
      _ => false
    }
    assert_true(rejected)
    assert_eq(index.length(), 1)
    assert_eq(index.revision(), 1)
    assert_eq(index.query_point(tp(0.5, 0.5)).hits, [1])
    assert_eq(index.validate(), [])
  }
}
