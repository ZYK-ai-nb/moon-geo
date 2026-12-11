///|
/// Only divergent changes conflict. Two editors arriving at exactly the
/// same ordered geometry are already reconciled, including shared deletions.
#derive(Debug, Eq)
pub(all) enum MergeReason {
  ConcurrentCreation
  ConcurrentReplacement
  DeletedByCurrent
  DeletedByProposal
}

///|
/// Each side retains its input geometry, so callers can show old boundaries
/// alongside both new alternatives and review their actual affected points.
#derive(Debug)
pub(all) struct RegionMergeConflict {
  id : Int32
  reason : MergeReason
  base : MultiPolygon?
  current : MultiPolygon?
  proposed : MultiPolygon?
}

///|
pub(all) enum MergeResolution {
  KeepCurrent
  TakeProposed
  ChooseShape(MultiPolygon)
  ChooseDeletion
}

///|
/// A review freezes the two branches for which choices are made. Applying
/// the resulting patch later still requires live revision and content checks.
struct RegionMergePlan {
  proposal : RegionPatch
  current : RegionSnapshot
  disputed : Array[RegionMergeConflict]
}

///|
pub fn RegionMergePlan::new(
  proposal : RegionPatch,
  current : RegionSnapshot,
) -> RegionMergePlan {
  let disputed = []
  for delta in proposal.deltas {
    let id = delta.id()
    let live = current.get_region(id)
    let base = delta.before()
    let proposed = delta.after()
    if revision_same_shape(live, base) || revision_same_shape(live, proposed) {
      continue
    }
    let reason = match delta {
      Created(_, _) => ConcurrentCreation
      Deleted(_, _) => DeletedByProposal
      Updated(_, _, _) =>
        if live is None {
          DeletedByCurrent
        } else {
          ConcurrentReplacement
        }
    }
    disputed.push({ id, reason, base, current: live, proposed, })
  }
  { proposal, current, disputed, }
}

///|
pub fn RegionMergePlan::conflicts(
  self : RegionMergePlan,
) -> Array[RegionMergeConflict] {
  self.disputed.copy()
}

///|
/// Each disputed ID needs exactly one explicit resolution. Extra choices
/// cannot target unrelated records. Failures leave the review reusable.
/// The output is a guarded patch, never an immediate edit.
pub fn RegionMergePlan::resolve(
  self : RegionMergePlan,
  choices : Array[(Int32, MergeResolution)],
) -> RegionPatch raise RevisionError {
  let disputed : Map[Int32, Bool] = Map([])
  for conflict in self.disputed {
    disputed[conflict.id] = true
  }
  let decisions : Map[Int32, MergeResolution] = Map([])
  for entry in choices {
    let (id, resolution) = entry
    if !disputed.contains(id) {
      raise EditFailure("ID \{id} has no merge conflict")
    }
    if decisions.contains(id) {
      raise EditFailure("duplicate resolution for ID \{id}")
    }
    if resolution is ChooseShape(shape) && shape.polygons.is_empty() {
      raise EditFailure("empty geometry for ID \{id}")
    }
    decisions[id] = resolution
  }
  let unresolved = []
  for conflict in self.disputed {
    if !decisions.contains(conflict.id) {
      unresolved.push(conflict.id)
    }
  }
  if !unresolved.is_empty() {
    raise MergeConflict(unresolved)
  }
  self.proposal.combine(self.current, decisions)
}
