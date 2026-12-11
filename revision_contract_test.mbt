///|
fn reviewed_box(
  x : Double,
  y~ : Double = 0.0,
  size~ : Double = 2.0,
) -> @moon-geo.MultiPolygon raise {
  @moon-geo.MultiPolygon::from_polygon(
    @moon-geo.Polygon::new([
      @moon-geo.Point::new(x, y),
      @moon-geo.Point::new(x + size, y),
      @moon-geo.Point::new(x + size, y + size),
      @moon-geo.Point::new(x, y + size),
    ]),
  )
}

///|
test "snapshot separates the directory, array and geometry from future edits" {
  let shape = reviewed_box(0.0)
  let entries = [(2147483647, shape), (-2147483648, shape), (0, shape)]
  let snapshot = @moon-geo.RegionSnapshot::new(entries, revision=1)
  entries.clear()
  snapshot.entries().clear()
  snapshot.ids().clear()
  guard snapshot.get_region(-2147483648) is Some(region) else {
    fail("missing")
  }
  region.polygons()[0].shell().clear()
  let restored = snapshot.build_index(capacity=4)
  let point = @moon-geo.Point::new(1.0, 1.0)
  assert_eq(restored.ids(), [-2147483648, 0, 2147483647])
  assert_eq(restored.revision(), 1)
  assert_eq(restored.query_point(point).hits, snapshot.ids())
  assert_true(restored.remove(0))
  assert_true(restored.get_region(0) is None)
  assert_true(snapshot.get_region(0) is Some(_))
  assert_eq(snapshot.build_index().length(), 3)
  assert_eq(snapshot.revision(), 1)
  assert_eq(restored.validate(), [])
}

///|
test "snapshot rejects invalid stores and reconstruction capacity" {
  let a = reviewed_box(0.0)
  let empty = @moon-geo.MultiPolygon::new([])
  for
    (entries, revision) in [([(0, a), (0, a)], 1), ([(1, empty)], 0), ([], -1)] {
    assert_true(
      try {
        ignore(@moon-geo.RegionSnapshot::new(entries, revision~))
        false
      } catch {
        @moon-geo.InvalidSnapshot(_) => true
        _ => false
      },
    )
  }
  let state = @moon-geo.RegionSnapshot::new([], revision=0)
  assert_true(
    try {
      ignore(state.build_index(capacity=129))
      false
    } catch {
      @moon-geo.InvalidSnapshot(_) => true
      _ => false
    },
  )
  assert_eq(state.build_index().ids(), [])
}

///|
test "patch application compares unchanged source geometry even with equal version" {
  let a = reviewed_box(0.0)
  let b = reviewed_box(10.0)
  let source = @moon-geo.RegionSnapshot::new([(2, a), (3, b)], revision=55)
  let target = @moon-geo.RegionSnapshot::new(
    [(1, b), (3, b), (4, a)],
    revision=9,
  )
  let patch = source.diff(target)
  let wrong = @moon-geo.RegionSnapshot::new([(2, a), (3, a)], revision=55).build_index()
  let stats = wrong.stats()
  assert_true(
    try {
      ignore(wrong.apply_patch(patch, expected_revision=55))
      false
    } catch {
      @moon-geo.SourceMismatch(3) => true
      _ => false
    },
  )
  assert_eq(wrong.stats(), stats)
  assert_eq(wrong.revision(), 55)
  assert_eq(wrong.query_point(@moon-geo.Point::new(1.0, 1.0)).hits, [2, 3])
  assert_eq(patch.inserted(), [1, 4])
  assert_eq(patch.removed(), [2])
  assert_eq(patch.replaced(), [])
  patch.deltas().clear()
  let live = source.build_index()
  assert_eq(live.apply_patch(patch, expected_revision=55), 56)
  assert_true(live.snapshot().same_content(target))
  assert_eq(live.apply_patch(patch.inverse(), expected_revision=56), 57)
  assert_true(live.snapshot().same_content(source))
  assert_eq(live.restore(target, expected_revision=57), 58)
  assert_eq(live.restore(target, expected_revision=58), 58)
  assert_true(
    try {
      ignore(live.restore(target, expected_revision=55))
      false
    } catch {
      @moon-geo.StaleRevision(55, 58) => true
      _ => false
    },
  )
}

///|
test "preview is a net content proposal even when an executed batch consumes a revision" {
  let index = @moon-geo.RegionIndex::new()
  let shape = reviewed_box(0.0)
  let changes = [@moon-geo.Insert(1, shape), @moon-geo.Remove(1)]
  let patch = index.preview_batch(changes, expected_revision=0)
  assert_eq(patch.length(), 0)
  assert_eq(patch.target().revision(), 0)
  assert_eq(index.apply_patch(patch, expected_revision=0), 0)
  assert_eq(index.apply_batch(changes, expected_revision=0), 1)
  assert_true(index.snapshot().same_content(patch.target()))
  assert_true(
    try {
      ignore(
        index.preview_batch(
          [@moon-geo.Insert(7, shape), @moon-geo.Remove(2)],
          expected_revision=1,
        ),
      )
      false
    } catch {
      @moon-geo.EditFailure(_) => true
      _ => false
    },
  )
  assert_eq(index.ids(), [])
  let valid = index.preview_batch(
    [@moon-geo.Insert(4, shape)],
    expected_revision=1,
  )
  assert_eq(valid.target().ids(), [4])
  assert_eq(valid.target().revision(), 2)
  assert_eq(index.revision(), 1)
  assert_eq(index.ids(), [])
}

///|
test "ordered composition, partial approval and rebase retain unrelated records" {
  let a = reviewed_box(0.0)
  let b = reviewed_box(10.0)
  let c = reviewed_box(20.0)
  let source = @moon-geo.RegionSnapshot::new([(1, a), (2, b)], revision=5)
  let final_state = @moon-geo.RegionSnapshot::new([(1, b), (3, c)], revision=6)
  let patch = source.diff(final_state)
  assert_eq(patch.replaced(), [1])
  let approved = patch.select([3, 1])
  assert_eq(approved.target().ids(), [1, 2, 3])
  let remaining = patch.rebase(approved.target())
  assert_eq(remaining.removed(), [2])
  assert_eq(remaining.length(), 1)
  assert_true(approved.compose(remaining).target().same_content(final_state))
  assert_eq(patch.compose(patch.inverse()).length(), 0)
  assert_true(
    try {
      ignore(remaining.compose(approved))
      false
    } catch {
      @moon-geo.SourceMismatch(_) => true
      _ => false
    },
  )
  for selection in [[3, 3], [0]] {
    assert_true(
      try {
        ignore(patch.select(selection))
        false
      } catch {
        @moon-geo.EditFailure(_) => true
        _ => false
      },
    )
  }
  let other = @moon-geo.RegionSnapshot::new(
    [(1, a), (2, b), (99, c)],
    revision=7,
  )
  let joined = patch.rebase(other)
  assert_eq(joined.target().ids(), [1, 3, 99])
  assert_eq(joined.target().revision(), 8)
  let idempotent = patch.rebase(joined.target())
  assert_eq(idempotent.length(), 0)
  assert_eq(idempotent.target().revision(), 8)
}

///|
test "all four three-way disputes require one explicit decision each" {
  let a = reviewed_box(0.0)
  let b = reviewed_box(10.0)
  let c = reviewed_box(20.0)
  let source = @moon-geo.RegionSnapshot::new(
    [(2, a), (3, a), (4, a), (5, a)],
    revision=2,
  )
  let live = @moon-geo.RegionSnapshot::new(
    [(1, a), (2, b), (4, c), (7, c)],
    revision=3,
  )
  let goal = @moon-geo.RegionSnapshot::new([(1, b), (2, c), (3, c)], revision=3)
  let patch = source.diff(goal)
  assert_eq(patch.conflicts(live), [1, 2, 3, 4])
  let review = @moon-geo.RegionMergePlan::new(patch, live)
  assert_eq(review.conflicts().map(c => c.reason), [
    @moon-geo.ConcurrentCreation,
    @moon-geo.ConcurrentReplacement,
    @moon-geo.DeletedByCurrent,
    @moon-geo.DeletedByProposal,
  ])
  review.conflicts().clear()
  assert_true(
    try {
      ignore(patch.rebase(live))
      false
    } catch {
      @moon-geo.MergeConflict(ids) => ids == [1, 2, 3, 4]
      _ => false
    },
  )
  assert_true(
    try {
      ignore(review.resolve([(3, @moon-geo.TakeProposed)]))
      false
    } catch {
      @moon-geo.MergeConflict(ids) => ids == [1, 2, 4]
      _ => false
    },
  )
  let empty = @moon-geo.MultiPolygon::new([])
  for
    choices in [
      [(5, @moon-geo.TakeProposed)],
      [(3, @moon-geo.KeepCurrent), (3, @moon-geo.ChooseDeletion)],
      [(2, @moon-geo.ChooseShape(empty))],
    ] {
    assert_true(
      try {
        ignore(review.resolve(choices))
        false
      } catch {
        @moon-geo.EditFailure(_) => true
        _ => false
      },
    )
  }
  let resolved = review.resolve([
    (4, @moon-geo.ChooseDeletion),
    (1, @moon-geo.KeepCurrent),
    (2, @moon-geo.ChooseShape(a)),
    (3, @moon-geo.TakeProposed),
  ])
  let index = live.build_index()
  assert_eq(index.apply_patch(resolved, expected_revision=3), 4)
  assert_eq(index.ids(), [1, 2, 3, 7])
  assert_eq(index.query_point(@moon-geo.Point::new(1.0, 1.0)).hits, [1, 2])
  assert_eq(index.query_point(@moon-geo.Point::new(21.0, 1.0)).hits, [3, 7])
  assert_eq(index.validate(), [])
}

///|
test "history moves across reused IDs and preserves redo on rejected branch" {
  let original = @moon-geo.RegionIndex::new()
  let a = reviewed_box(0.0)
  let b = reviewed_box(10.0)
  original.insert(1, a)
  let history = @moon-geo.RegionHistory::new(original, limit=3)
  assert_true(original.remove(1))
  assert_true(history.checkout().remove(1))
  assert_eq(history.snapshot().ids(), [1])
  assert_eq(history.apply_batch([@moon-geo.Remove(1)], expected_revision=1), 2)
  assert_eq(
    history.apply_batch([@moon-geo.Insert(1, b)], expected_revision=2),
    3,
  )
  assert_eq(
    history.apply_batch(
      [
        @moon-geo.Replace(1, a),
        @moon-geo.Replace(1, b),
        @moon-geo.Replace(1, a),
      ],
      expected_revision=3,
    ),
    4,
  )
  guard history.undo_record() is Some(rows) else { fail("row") }
  assert_eq(rows.length(), 1)
  rows.clear()
  let pending = history.preview_undo(expected_revision=4, steps=3)
  assert_eq(pending.revision(), 5)
  assert_true(pending.same_content(history.snapshot()))
  assert_eq(history.undo_count(), 3)
  assert_eq(history.undo(expected_revision=4, steps=3), 5)
  assert_eq(history.redo_count(), 3)
  assert_eq(history.preview_redo(expected_revision=5).ids(), [])
  assert_eq(history.redo_count(), 3)
  assert_true(
    try {
      ignore(
        history.apply_batch(
          [@moon-geo.Remove(1), @moon-geo.Remove(4)],
          expected_revision=5,
        ),
      )
      false
    } catch {
      @moon-geo.EditFailure(_) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(history.redo(expected_revision=3, steps=2))
      false
    } catch {
      @moon-geo.StaleRevision(3, 5) => true
      _ => false
    },
  )
  assert_eq(history.redo_count(), 3)
  assert_eq(history.redo(expected_revision=5, steps=2), 6)
  assert_eq(history.query_point(@moon-geo.Point::new(11.0, 1.0)).hits, [1])
  assert_eq(
    history.apply_batch([@moon-geo.Replace(1, b)], expected_revision=6),
    7,
  )
  assert_eq(history.redo_count(), 1)
  assert_eq(
    history.apply_batch([@moon-geo.Insert(2, a)], expected_revision=7),
    8,
  )
  assert_eq(history.redo_count(), 0)
  assert_true(
    try {
      ignore(history.redo(expected_revision=8))
      false
    } catch {
      @moon-geo.NoRedo => true
      _ => false
    },
  )
  assert_eq(history.checkout().validate(), [])
  history.forget()
  assert_eq(history.undo_count(), 0)
  assert_eq(history.snapshot().ids(), [1, 2])
  assert_eq(history.revision(), 8)
}
