///|
test "independent linear edit log agrees across ring wrap, pruning, undo and redo" {
  for limit in [1, 2, 3, 7, 32] {
    let history = @moon-geo.RegionHistory::new(
      @moon-geo.RegionIndex::new(),
      limit~,
    )
    let states : Array[Array[Int32]] = [[]]
    let mut current = 0
    for step in 0..<180 {
      if step % 5 == 2 && current > 0 {
        let count = if step % 3 == 0 { current } else { 1 }
        ignore(history.undo(expected_revision=step, steps=count))
        current -= count
      } else if step % 4 == 3 && current + 1 < states.length() {
        let count = states.length() - current - 1
        ignore(history.redo(expected_revision=step, steps=count))
        current += count
      } else {
        let id = step - 90
        ignore(
          history.apply_batch(
            [@moon-geo.Insert(id, reviewed_box(step.to_double() * 3.0))],
            expected_revision=step,
          ),
        )
        states.truncate(current + 1)
        let next = states[current].copy()
        next.push(id)
        states.push(next)
        if states.length() > limit + 1 {
          ignore(states.remove(0))
        }
        current = states.length() - 1
      }
      assert_eq(history.snapshot().ids(), states[current])
      assert_eq(history.undo_count(), current)
      assert_eq(history.redo_count(), states.length() - 1 - current)
      assert_eq(history.revision(), step + 1)
      assert_true(history.undo_record(offset=current) is None)
      assert_true(history.redo_record(offset=history.redo_count()) is None)
      if step % 11 == 0 {
        assert_eq(history.checkout().validate(), [])
      }
    }
  }
}

///|
test "history restores as a new reversible group and rejects unavailable movements" {
  let index = @moon-geo.RegionIndex::new()
  let blank = index.snapshot()
  assert_true(
    try {
      ignore(@moon-geo.RegionHistory::new(index, limit=0))
      false
    } catch {
      @moon-geo.InvalidHistoryLimit(0) => true
      _ => false
    },
  )
  let history = @moon-geo.RegionHistory::new(index)
  let state = @moon-geo.RegionSnapshot::new(
    [(5, reviewed_box(1.0))],
    revision=777,
  )
  assert_eq(history.apply_patch(blank.diff(state), expected_revision=0), 1)
  assert_eq(history.restore(blank, expected_revision=1), 2)
  assert_true(
    try {
      ignore(history.undo(expected_revision=2, steps=3))
      false
    } catch {
      @moon-geo.NoUndo => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(history.undo(expected_revision=2, steps=0))
      false
    } catch {
      @moon-geo.EditFailure(_) => true
      _ => false
    },
  )
  assert_eq(history.undo_count(), 2)
  assert_eq(history.undo(expected_revision=2), 3)
  assert_true(history.snapshot().same_content(state))
  guard history.redo_record() is Some(edits) else { fail("redo missing") }
  edits.clear()
  assert_eq(history.redo(expected_revision=3), 4)
  assert_true(history.snapshot().same_content(blank))
}

///|
test "revision exhaustion does not spend a journal group" {
  let blank = @moon-geo.RegionSnapshot::new([], revision=2147483646)
  let live = blank.build_index()
  let history = @moon-geo.RegionHistory::new(live, limit=1)
  assert_eq(
    history.apply_batch(
      [@moon-geo.Insert(4, reviewed_box(0.0))],
      expected_revision=2147483646,
    ),
    2147483647,
  )
  assert_true(
    try {
      ignore(history.undo(expected_revision=2147483647))
      false
    } catch {
      @moon-geo.EditFailure(_) => true
      _ => false
    },
  )
  assert_eq(history.undo_count(), 1)
  assert_eq(history.snapshot().ids(), [4])
  assert_eq(
    history.restore(history.snapshot(), expected_revision=2147483647),
    2147483647,
  )
}

///|
test "impact compares both footprints and keeps full hit lists and duplicate samples" {
  let fixed = reviewed_box(-1.0, y=-1.0, size=106.0)
  let before = @moon-geo.RegionSnapshot::new(
    [(4, reviewed_box(0.0)), (-8, fixed)],
    revision=2,
  )
  let after = @moon-geo.RegionSnapshot::new(
    [(4, reviewed_box(100.0)), (-8, fixed)],
    revision=3,
  )
  let old = @moon-geo.Point::new(1.0, 1.0)
  let far = @moon-geo.Point::new(101.0, 1.0)
  let middle = @moon-geo.Point::new(50.0, 1.0)
  let plan = @moon-geo.ImpactPlan::new(before, after, capacity=4)
  let report = plan.evaluate([old, middle, far, old])
  assert_eq(report.points_tested, 4)
  assert_eq(report.points_refined, 3)
  assert_eq(report.changes.map(row => row.sample), [0, 2, 3])
  assert_eq(report.changes[0].before, [-8, 4])
  assert_eq(report.changes[0].after, [-8])
  assert_eq(report.changes[1].added, [4])
  assert_eq(report.changes[2].removed, [4])
  assert_eq(report.changes[0].transitions[0].after, None)
  let groups = report.by_region()
  assert_eq(groups.length(), 1)
  assert_eq(groups[0].gained, [2])
  assert_eq(groups[0].lost, [0, 3])
  assert_eq(groups[0].changed_samples, [0, 2, 3])
  assert_eq(plan.evaluate([middle]).changes, [])
  let old_again = @moon-geo.RegionSnapshot::new(before.entries(), revision=47)
  let none = before.impact(old_again, [old])
  assert_eq(none.before_revision, 2)
  assert_eq(none.after_revision, 47)
  assert_eq(none.points_refined, 0)
  assert_eq(none.changes, [])
}

///|
test "excluded boundary evidence survives when both hit lists are empty" {
  let outer = reviewed_box(0.0, size=8.0).polygons()[0]
  let hole = reviewed_box(2.0, y=2.0, size=4.0).polygons()[0]
  let shape = @moon-geo.MultiPolygon::from_polygon(
    @moon-geo.Polygon::new(outer.shell(), holes=[hole.shell()]),
  )
  let before = @moon-geo.RegionSnapshot::new([], revision=0)
  let after = @moon-geo.RegionSnapshot::new([(13, shape)], revision=1)
  let edge = @moon-geo.Point::new(2.0, 4.0)
  let void_point = @moon-geo.Point::new(4.0, 4.0)
  let excluded = before.impact(
    after,
    [edge, void_point],
    include_boundary=false,
  )
  assert_eq(excluded.changes.length(), 1)
  assert_eq(excluded.changes[0].before, [])
  assert_eq(excluded.changes[0].after, [])
  guard excluded.changes[0].transitions[0].after is Some(decision) &&
    decision.boundary is Some(witness) else {
    fail("witness")
  }
  assert_eq(decision.location, @moon-geo.OnBoundary)
  assert_eq(witness.ring, 1)
  assert_eq(excluded.by_region()[0].boundary_changes, [0])
  let included = before.impact(
    after,
    [edge, void_point],
    rule=@moon-geo.NonZero,
  )
  assert_eq(included.changes[0].added, [13])
  let reverse = after.impact(before, [edge, void_point])
  assert_eq(reverse.changes[0].removed, [13])
}

///|
test "boundary witnesses and component ordering are observable edits" {
  let p = reviewed_box(0.0).polygons()[0]
  let q = reviewed_box(10.0).polygons()[0]
  let a = @moon-geo.MultiPolygon::new([p, q])
  let b = @moon-geo.MultiPolygon::new([q, p])
  let old = @moon-geo.RegionSnapshot::new([(7, a)], revision=2)
  let revised = @moon-geo.RegionSnapshot::new([(7, b)], revision=3)
  assert_eq(old.diff(revised).replaced(), [7])
  let report = old.impact(revised, [
    @moon-geo.Point::new(1.0, 1.0),
    @moon-geo.Point::new(0.0, 1.0),
  ])
  assert_eq(report.changes.length(), 2)
  assert_eq(report.changes[0].added, [])
  assert_eq(report.changes[1].removed, [])
  assert_eq(report.by_region()[0].boundary_changes, [1])
  guard report.changes[0].transitions[0].before is Some(first) &&
    report.changes[0].transitions[0].after is Some(second) else {
    fail("decisions")
  }
  assert_eq(first.component, Some(0))
  assert_eq(second.component, Some(1))
}
