///|
/// A private index and bounded, bidirectional edit journal. Each retained
/// group stores the earliest before and latest after shape per changed ID.
/// No caller can mutate the live index behind the journal's back.
struct RegionHistory {
  index : RegionIndex
  limit : Int32
  records : Array[Array[RegionDelta]]
  mut start : Int32
  mut size : Int32
  mut cursor : Int32
}

///|
/// Start a detached editing session. Storage grows with actual use, not the
/// configured limit. Eviction discards the oldest complete group.
pub fn RegionHistory::new(
  index : RegionIndex,
  limit~ : Int32 = 32,
) -> RegionHistory raise RevisionError {
  if limit < 1 {
    raise InvalidHistoryLimit(limit)
  }
  let owned = index.stage()
  owned.revision = index.revision
  { index: owned, limit, records: [], start: 0, size: 0, cursor: 0, }
}

///|
/// Return a writable fork without exposing the journal's mutable tree.
pub fn RegionHistory::checkout(self : RegionHistory) -> RegionIndex {
  let copy = self.index.stage()
  copy.revision = self.index.revision
  copy
}

///|
pub fn RegionHistory::snapshot(self : RegionHistory) -> RegionSnapshot {
  self.index.snapshot()
}

///|
pub fn RegionHistory::revision(self : RegionHistory) -> Int32 {
  self.index.revision
}

///|
/// Query the live state without building a separate index for each point.
pub fn RegionHistory::query_point(
  self : RegionHistory,
  point : Point,
  include_boundary~ : Bool = true,
  rule~ : FillRule = EvenOdd,
) -> RegionQueryReport {
  self.index.query_point(point, include_boundary~, rule~)
}

///|
pub fn RegionHistory::undo_count(self : RegionHistory) -> Int32 {
  self.cursor
}

///|
pub fn RegionHistory::redo_count(self : RegionHistory) -> Int32 {
  self.size - self.cursor
}

///|
// Logical offsets span [0, limit). Avoid start + offset overflowing if
// the retention policy is very large.
fn RegionHistory::slot(self : RegionHistory, offset : Int32) -> Int32 {
  let remaining = self.limit - self.start
  if offset < remaining {
    self.start + offset
  } else {
    offset - remaining
  }
}

///|
/// Inspect a historical group, newest applied first. Returned deltas describe
/// the forward edit, even when reviewing an undo. The array is detached.
pub fn RegionHistory::undo_record(
  self : RegionHistory,
  offset~ : Int32 = 0,
) -> Array[RegionDelta]? {
  if offset < 0 || offset >= self.cursor {
    return None
  }
  Some(self.records[self.slot(self.cursor - 1 - offset)].copy())
}

///|
/// Inspect a redo group, nearest undone group first.
pub fn RegionHistory::redo_record(
  self : RegionHistory,
  offset~ : Int32 = 0,
) -> Array[RegionDelta]? {
  if offset < 0 || offset >= self.redo_count() {
    return None
  }
  Some(self.records[self.slot(self.cursor + offset)].copy())
}

///|
/// Forget prior geometry and redo branches without changing live contents
/// or consuming a revision. Already exported snapshots remain usable.
pub fn RegionHistory::forget(self : RegionHistory) -> Unit {
  self.records.clear()
  self.start = 0
  self.size = 0
  self.cursor = 0
}

///|
fn RegionHistory::remember(
  self : RegionHistory,
  deltas : Array[RegionDelta],
) -> Unit {
  if deltas.is_empty() {
    return
  }
  // Release references to abandoned redo shapes immediately. Do this only
  // after the replacement branch has passed all mutation preconditions.
  for i in self.cursor..<self.size {
    self.records[self.slot(i)] = []
  }
  self.size = self.cursor
  if self.size == self.limit {
    self.records[self.start] = deltas
    self.start = if self.start == self.limit - 1 { 0 } else { self.start + 1 }
    return
  }
  let slot = self.slot(self.size)
  if slot == self.records.length() {
    self.records.push(deltas)
  } else {
    self.records[slot] = deltas
  }
  self.size += 1
  self.cursor += 1
}

///|
/// Apply one strict batch. Repeated writes to the same ID consume only one
/// history delta. A successful net-zero batch follows apply_batch revision
/// semantics but does not create an undo step or drop an existing redo branch.
pub fn RegionHistory::apply_batch(
  self : RegionHistory,
  changes : Array[RegionChange],
  expected_revision~ : Int32,
) -> Int32 raise RevisionError {
  self.index.require_revision(expected_revision)
  let before : Map[Int32, MultiPolygon?] = Map([])
  for change in changes {
    let id = match change {
      Insert(id, _) | Remove(id) | Replace(id, _) => id
    }
    if !before.contains(id) {
      before[id] = self.index.get_region(id)
    }
  }
  let version = revision_commit(self.index, changes, expected_revision)
  let deltas = []
  for id, old in before {
    if revision_delta(id, old, self.index.get_region(id)) is Some(delta) {
      deltas.push(delta)
    }
  }
  deltas.sort_by_key(item => item.id())
  self.remember(deltas)
  version
}

///|
/// Commit a reviewed patch to this session. Its unchanged source IDs are
/// checked too. A conflict preserves both history branches.
pub fn RegionHistory::apply_patch(
  self : RegionHistory,
  patch : RegionPatch,
  expected_revision~ : Int32,
) -> Int32 raise RevisionError {
  let version = self.index.apply_patch(patch, expected_revision~)
  self.remember(patch.deltas)
  version
}

///|
/// Restore a saved state as one reversible edit.
pub fn RegionHistory::restore(
  self : RegionHistory,
  target : RegionSnapshot,
  expected_revision~ : Int32,
) -> Int32 raise RevisionError {
  self.index.require_revision(expected_revision)
  let patch = self.snapshot().diff(target)
  self.apply_patch(patch, expected_revision~)
}

///|
// Keep a small simulated directory of only the IDs affected so far. Verify
// every link before publishing a multi-step undo/redo, including deletions
// followed by reuse of the same identifier across several groups.
fn RegionHistory::movement(
  self : RegionHistory,
  steps : Int32,
  backwards : Bool,
) -> Array[RegionChange] raise RevisionError {
  if steps < 1 {
    raise EditFailure("history steps must be positive")
  }
  if backwards && steps > self.undo_count() {
    raise NoUndo
  }
  if !backwards && steps > self.redo_count() {
    raise NoRedo
  }
  let edits = []
  let pending : Map[Int32, MultiPolygon?] = Map([])
  for step in 0..<steps {
    let offset = if backwards {
      self.cursor - 1 - step
    } else {
      self.cursor + step
    }
    let record = self.records[self.slot(offset)]
    for original in record {
      let delta = if backwards { original.inverse() } else { original }
      let id = delta.id()
      let current = match pending.get(id) {
        Some(previous) => previous
        None => self.index.get_region(id)
      }
      if !revision_same_shape(current, delta.before()) {
        raise SourceMismatch(id)
      }
      edits.push(delta.as_change())
      pending[id] = delta.after()
    }
  }
  edits
}

///|
/// Simulate a movement without losing an abandoned branch or spending a
/// revision. Unlike a net patch preview, a multi-step round trip returns
/// the new revision even when its content matches the starting point.
fn RegionHistory::preview_movement(
  self : RegionHistory,
  expected : Int32,
  steps : Int32,
  backwards : Bool,
) -> RegionSnapshot raise RevisionError {
  self.index.require_revision(expected)
  let changes = self.movement(steps, backwards)
  let fork = self.checkout()
  ignore(revision_commit(fork, changes, expected))
  fork.snapshot()
}

///|
/// Proposed state after undo, suitable for point-impact review.
pub fn RegionHistory::preview_undo(
  self : RegionHistory,
  expected_revision~ : Int32,
  steps~ : Int32 = 1,
) -> RegionSnapshot raise RevisionError {
  self.preview_movement(expected_revision, steps, true)
}

///|
/// Proposed state after redo without changing either journal count.
pub fn RegionHistory::preview_redo(
  self : RegionHistory,
  expected_revision~ : Int32,
  steps~ : Int32 = 1,
) -> RegionSnapshot raise RevisionError {
  self.preview_movement(expected_revision, steps, false)
}

///|
/// Undo one or more complete groups as a single atomic batch. Successful
/// history movement always consumes one new revision, including a cycle.
pub fn RegionHistory::undo(
  self : RegionHistory,
  expected_revision~ : Int32,
  steps~ : Int32 = 1,
) -> Int32 raise RevisionError {
  self.index.require_revision(expected_revision)
  let changes = self.movement(steps, true)
  let version = revision_commit(self.index, changes, expected_revision)
  self.cursor -= steps
  version
}

///|
/// Redo one or more groups, in their original chronological order.
pub fn RegionHistory::redo(
  self : RegionHistory,
  expected_revision~ : Int32,
  steps~ : Int32 = 1,
) -> Int32 raise RevisionError {
  self.index.require_revision(expected_revision)
  let changes = self.movement(steps, false)
  let version = revision_commit(self.index, changes, expected_revision)
  self.cursor += steps
  version
}
