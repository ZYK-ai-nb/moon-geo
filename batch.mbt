///|
/// Changes are applied in array order. Replace and Remove require a live ID.
pub(all) enum RegionChange {
  Insert(Int32, MultiPolygon)
  Replace(Int32, MultiPolygon)
  Remove(Int32)
}

///|
#derive(Debug)
pub(all) suberror BatchError {
  RevisionConflict(Int32, Int32)
  InvalidBatch(String)
  ChangeRejected(Int32, String)
}

///|
// All mutable nodes and arrays must be independent, including children that
// are reached only during condense/reinsertion. Entries and bounds are values.
fn copy_branch(node : RNode) -> RNode {
  {
    bounds: node.bounds,
    leaf: node.leaf,
    entries: node.entries.copy(),
    children: node.children.map(copy_branch),
  }
}

///|
fn RegionIndex::stage(self : RegionIndex) -> RegionIndex {
  let tree = self.tree
  {
    tree: {
      root: tree.root.map(copy_branch),
      capacity: tree.capacity,
      minimum: tree.minimum,
      directory: tree.directory.copy(),
      splits: tree.splits,
      condenses: tree.condenses,
    },
    // Geometry is immutable through its public API. Only the ID map changes.
    regions: self.regions.copy(),
    revision: 0,
  }
}

///|
fn stage_edit(
  index : RegionIndex,
  change : RegionChange,
) -> Int32? raise GeoError {
  match change {
    Insert(id, region) => {
      index.insert(id, region)
      None
    }
    Replace(id, region) =>
      if index.replace(id, region) {
        None
      } else {
        Some(id)
      }
    Remove(id) => if index.remove(id) { None } else { Some(id) }
  }
}

///|
/// Atomically apply a nonempty group to this single-threaded index.
/// A stale expected revision or a rejected change leaves the original tree,
/// directory, statistics and revision untouched. Success advances once.
/// ChangeRejected positions are zero-based. Staging costs O(n) extra space.
pub fn RegionIndex::apply_batch(
  self : RegionIndex,
  changes : Array[RegionChange],
  expected_revision~ : Int32,
) -> Int32 raise BatchError {
  if self.revision != expected_revision {
    raise RevisionConflict(expected_revision, self.revision)
  }
  if changes.is_empty() {
    raise InvalidBatch("batch requires at least one change")
  }
  if self.revision == 2147483647 {
    raise InvalidBatch("revision exhausted")
  }
  let staged = self.stage()
  for i, change in changes {
    let missing = stage_edit(staged, change) catch {
      DuplicateId(id) => raise ChangeRejected(i, "duplicate feature id: \{id}")
      InvalidPolygon(message) => raise ChangeRejected(i, message)
      _ => raise ChangeRejected(i, "index change failed")
    }
    if missing is Some(id) {
      raise ChangeRejected(i, "missing feature id: \{id}")
    }
  }
  if !staged.validate().is_empty() {
    raise InvalidBatch("inconsistent staged index")
  }
  self.tree = staged.tree
  self.regions = staged.regions
  self.revision += 1
  self.revision
}
