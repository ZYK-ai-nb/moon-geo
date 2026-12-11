///|
/// Complete before and after images are retained only for touched IDs.
/// The enum makes an empty-to-empty edit unrepresentable.
pub(all) enum RegionDelta {
  Created(Int32, MultiPolygon)
  Deleted(Int32, MultiPolygon)
  Updated(Int32, MultiPolygon, MultiPolygon)
}

///|
pub fn RegionDelta::id(self : RegionDelta) -> Int32 {
  match self {
    Created(id, _) | Deleted(id, _) | Updated(id, _, _) => id
  }
}

///|
pub fn RegionDelta::before(self : RegionDelta) -> MultiPolygon? {
  match self {
    Created(_, _) => None
    Deleted(_, shape) | Updated(_, shape, _) => Some(shape)
  }
}

///|
pub fn RegionDelta::after(self : RegionDelta) -> MultiPolygon? {
  match self {
    Deleted(_, _) => None
    Created(_, shape) | Updated(_, _, shape) => Some(shape)
  }
}

///|
pub fn RegionDelta::inverse(self : RegionDelta) -> RegionDelta {
  match self {
    Created(id, value) => Deleted(id, value)
    Deleted(id, value) => Created(id, value)
    Updated(id, old, value) => Updated(id, value, old)
  }
}

///|
fn RegionDelta::as_change(self : RegionDelta) -> RegionChange {
  match self {
    Created(id, shape) => Insert(id, shape)
    Deleted(id, _) => Remove(id)
    Updated(id, _, shape) => Replace(id, shape)
  }
}

///|
fn revision_delta(
  id : Int32,
  before : MultiPolygon?,
  after : MultiPolygon?,
) -> RegionDelta? {
  match (before, after) {
    (None, None) => None
    (Some(shape), None) => Some(Deleted(id, shape))
    (None, Some(shape)) => Some(Created(id, shape))
    (Some(left), Some(right)) =>
      if revision_same_shape(before, after) {
        None
      } else {
        Some(Updated(id, left, right))
      }
  }
}

///|
/// A patch describes a state transition, not the original order of commands.
/// Full endpoints protect unchanged IDs when applied to another index.
struct RegionPatch {
  source : RegionSnapshot
  target : RegionSnapshot
  deltas : Array[RegionDelta]
}

///|
/// Compute a deterministic ID-ordered difference in one merge pass.
/// Region geometry is compared structurally, not by bounding box or area.
pub fn RegionSnapshot::diff(
  self : RegionSnapshot,
  target : RegionSnapshot,
) -> RegionPatch {
  let deltas = []
  let mut i = 0
  let mut j = 0
  while i < self.length() && j < target.length() {
    let (left_id, left) = self.members[i]
    let (right_id, right) = target.members[j]
    if left_id < right_id {
      deltas.push(Deleted(left_id, left))
      i += 1
    } else if right_id < left_id {
      deltas.push(Created(right_id, right))
      j += 1
    } else {
      if !revision_same_shape(Some(left), Some(right)) {
        deltas.push(Updated(left_id, left, right))
      }
      i += 1
      j += 1
    }
  }
  while i < self.length() {
    let (id, geometry) = self.members[i]
    deltas.push(Deleted(id, geometry))
    i += 1
  }
  while j < target.length() {
    let (id, geometry) = target.members[j]
    deltas.push(Created(id, geometry))
    j += 1
  }
  { source: self, target, deltas, }
}

///|
pub fn RegionPatch::source(self : RegionPatch) -> RegionSnapshot {
  self.source
}

///|
pub fn RegionPatch::target(self : RegionPatch) -> RegionSnapshot {
  self.target
}

///|
pub fn RegionPatch::length(self : RegionPatch) -> Int32 {
  self.deltas.length()
}

///|
pub fn RegionPatch::deltas(self : RegionPatch) -> Array[RegionDelta] {
  self.deltas.copy()
}

///|
/// Convert to typed batch commands for inspection. A direct apply_batch call
/// with these commands omits apply_patch's source-content precondition.
pub fn RegionPatch::changes(self : RegionPatch) -> Array[RegionChange] {
  self.deltas.map(item => item.as_change())
}

///|
pub fn RegionPatch::inserted(self : RegionPatch) -> Array[Int32] {
  let ids = []
  for item in self.deltas {
    if item is Created(id, _) {
      ids.push(id)
    }
  }
  ids
}

///|
pub fn RegionPatch::removed(self : RegionPatch) -> Array[Int32] {
  let ids = []
  for item in self.deltas {
    if item is Deleted(id, _) {
      ids.push(id)
    }
  }
  ids
}

///|
pub fn RegionPatch::replaced(self : RegionPatch) -> Array[Int32] {
  let ids = []
  for item in self.deltas {
    if item is Updated(id, _, _) {
      ids.push(id)
    }
  }
  ids
}

///|
/// Inverting a patch does not rewind a live revision. Applying the inverse is
/// a new guarded commit, just like any other edit.
pub fn RegionPatch::inverse(self : RegionPatch) -> RegionPatch {
  {
    source: self.target,
    target: self.source,
    deltas: self.deltas.map(item => item.inverse()),
  }
}

///|
/// Build a partial proposal, for example to approve only reviewed edits.
/// Duplicate IDs or IDs not changed by this patch are rejected. The live
/// source check still covers unselected records. Rebase remaining work on
/// the accepted state before applying another part.
pub fn RegionPatch::select(
  self : RegionPatch,
  ids : Array[Int32],
) -> RegionPatch raise RevisionError {
  let choices : Map[Int32, MergeResolution] = Map([])
  for delta in self.deltas {
    choices[delta.id()] = KeepCurrent
  }
  for id in ids {
    match choices.get(id) {
      None => raise EditFailure("ID \{id} has no proposed change")
      Some(KeepCurrent) => choices[id] = TakeProposed
      Some(_) => raise EditFailure("duplicate selection for ID \{id}")
    }
  }
  self.combine(self.source, choices)
}

///|
/// Join adjacent logical transitions. Opposite edits cancel and chains of
/// replacements collapse to a single delta per ID.
pub fn RegionPatch::compose(
  self : RegionPatch,
  next : RegionPatch,
) -> RegionPatch raise RevisionError {
  if revision_first_mismatch(self.target, next.source) is Some(id) {
    raise SourceMismatch(id)
  }
  self.source.diff(next.target)
}

///|
/// Return conflicting IDs during a three-way merge. A concurrent change to
/// the same final geometry, even a simultaneous deletion, is not a conflict.
pub fn RegionPatch::conflicts(
  self : RegionPatch,
  onto : RegionSnapshot,
) -> Array[Int32] {
  RegionMergePlan::new(self, onto).conflicts().map(item => item.id)
}

///|
/// Rebase this proposed change onto another editor's state. Unrelated
/// changes survive. Divergent edits to one ID must be resolved by the caller.
/// Never guess a geometry union or silently choose one editor's polygon.
pub fn RegionPatch::rebase(
  self : RegionPatch,
  onto : RegionSnapshot,
) -> RegionPatch raise RevisionError {
  RegionMergePlan::new(self, onto).resolve([])
}

///|
fn RegionPatch::combine(
  self : RegionPatch,
  onto : RegionSnapshot,
  decisions : Map[Int32, MergeResolution],
) -> RegionPatch raise RevisionError {
  // Merge two sorted streams, skipping source IDs removed independently.
  let members = []
  let mut cursor = 0
  for delta in self.deltas {
    let id = delta.id()
    while cursor < onto.length() && onto.members[cursor].0 < id {
      members.push(onto.members[cursor])
      cursor += 1
    }
    if cursor < onto.length() && onto.members[cursor].0 == id {
      cursor += 1
    }
    let selected = match decisions.get(id) {
      None | Some(TakeProposed) => delta.after()
      Some(KeepCurrent) => onto.get_region(id)
      Some(ChooseShape(value)) => Some(value)
      Some(ChooseDeletion) => None
    }
    if selected is Some(shape) {
      members.push((id, shape))
    }
  }
  while cursor < onto.length() {
    members.push(onto.members[cursor])
    cursor += 1
  }
  let merged : RegionSnapshot = { revision: onto.revision, members, }
  let patch = onto.diff(merged)
  if patch.deltas.is_empty() {
    return patch
  }
  if onto.revision == 2147483647 {
    raise EditFailure("revision exhausted")
  }
  {
    source: onto,
    target: { revision: onto.revision + 1, members, },
    deltas: patch.deltas,
  }
}

///|
/// Verify both a caller-supplied live revision and all source IDs and shapes.
/// Endpoint versions are descriptive: different branches may share a number.
/// Empty patches still validate the preconditions, but do not advance time.
pub fn RegionIndex::apply_patch(
  self : RegionIndex,
  patch : RegionPatch,
  expected_revision~ : Int32,
) -> Int32 raise RevisionError {
  self.require_revision(expected_revision)
  if revision_first_mismatch(self.snapshot(), patch.source) is Some(id) {
    raise SourceMismatch(id)
  }
  if patch.deltas.is_empty() {
    return self.revision
  }
  revision_commit(self, patch.changes(), expected_revision)
}

///|
/// Restore content as an atomic live edit. The supplied target's version is
/// never assigned to this index, avoiding an ABA after undo/redo.
pub fn RegionIndex::restore(
  self : RegionIndex,
  snapshot : RegionSnapshot,
  expected_revision~ : Int32,
) -> Int32 raise RevisionError {
  self.require_revision(expected_revision)
  let patch = self.snapshot().diff(snapshot)
  if patch.deltas.is_empty() {
    return self.revision
  }
  revision_commit(self, patch.changes(), expected_revision)
}

///|
/// Stage a batch without publishing it. A patch represents the net changes;
/// applying an empty preview leaves the revision alone even if executing
/// the original nonempty command list directly would increment it.
pub fn RegionIndex::preview_batch(
  self : RegionIndex,
  changes : Array[RegionChange],
  expected_revision~ : Int32,
) -> RegionPatch raise RevisionError {
  self.require_revision(expected_revision)
  if changes.is_empty() {
    raise EditFailure("batch requires at least one change")
  }
  if self.revision == 2147483647 {
    raise EditFailure("revision exhausted")
  }
  let staged = self.stage()
  for i, change in changes {
    let missing = stage_edit(staged, change) catch {
      DuplicateId(id) => raise EditFailure("change \{i}: duplicate ID \{id}")
      InvalidPolygon(message) => raise EditFailure("change \{i}: \{message}")
      _ => raise EditFailure("change \{i}: invalid region")
    }
    if missing is Some(id) {
      raise EditFailure("change \{i}: missing ID \{id}")
    }
  }
  if !staged.validate().is_empty() {
    raise EditFailure("inconsistent staged index")
  }
  let before = self.snapshot()
  staged.revision = self.revision + 1
  let preview = before.diff(staged.snapshot())
  if preview.deltas.is_empty() {
    return { source: before, target: before, deltas: [], }
  }
  preview
}
