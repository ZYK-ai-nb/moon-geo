///|
/// Snapshot revisions are supplied by an upstream store or by a live index.
/// SourceMismatch identifies the first differing ID, including absent IDs.
#derive(Debug)
pub(all) suberror RevisionError {
  InvalidSnapshot(String)
  StaleRevision(Int32, Int32)
  SourceMismatch(Int32)
  EditFailure(String)
  NoUndo
  NoRedo
  InvalidHistoryLimit(Int32)
  MergeConflict(Array[Int32])
}

///|
/// Immutable ID-sorted view of validated regions. The R-tree's physical layout
/// and counters are deliberately excluded from the logical snapshot.
struct RegionSnapshot {
  revision : Int32
  members : Array[(Int32, MultiPolygon)]
}

///|
/// Import a logical state. One accepted batch can create multiple regions,
/// so the number of members does not determine the revision.
pub fn RegionSnapshot::new(
  entries : Array[(Int32, MultiPolygon)],
  revision~ : Int32,
) -> RegionSnapshot raise RevisionError {
  if revision < 0 {
    raise InvalidSnapshot("negative revision")
  }
  let members = entries.copy()
  members.sort_by_key(item => item.0)
  for i, item in members {
    let (id, geometry) = item
    if i > 0 && members[i - 1].0 == id {
      raise InvalidSnapshot("duplicate region ID \{id}")
    }
    if geometry.polygons.is_empty() {
      raise InvalidSnapshot("region \{id} has no polygon")
    }
  }
  { revision, members, }
}

///|
/// Capture the current contents independently of future inserts and removals.
/// Member arrays are detached. Shape objects are immutable via the public API.
pub fn RegionIndex::snapshot(self : RegionIndex) -> RegionSnapshot {
  let members : Array[(Int32, MultiPolygon)] = []
  for id, geometry in self.regions {
    members.push((id, geometry))
  }
  members.sort_by_key(item => item.0)
  { revision: self.revision, members, }
}

///|
/// Live IDs are returned in signed numeric order, not tree traversal order.
pub fn RegionIndex::ids(self : RegionIndex) -> Array[Int32] {
  let result = self.regions.keys().to_array()
  result.sort()
  result
}

///|
pub fn RegionIndex::get_region(self : RegionIndex, id : Int32) -> MultiPolygon? {
  self.regions.get(id)
}

///|
pub fn RegionSnapshot::length(self : RegionSnapshot) -> Int32 {
  self.members.length()
}

///|
pub fn RegionSnapshot::revision(self : RegionSnapshot) -> Int32 {
  self.revision
}

///|
/// A detached list suitable for serialization in deterministic ID order.
pub fn RegionSnapshot::entries(
  self : RegionSnapshot,
) -> Array[(Int32, MultiPolygon)] {
  self.members.copy()
}

///|
pub fn RegionSnapshot::ids(self : RegionSnapshot) -> Array[Int32] {
  self.members.map(item => item.0)
}

///|
/// Lookup without rebuilding an index. Binary search is over signed IDs.
pub fn RegionSnapshot::get_region(
  self : RegionSnapshot,
  id : Int32,
) -> MultiPolygon? {
  let mut start = 0
  let mut stop = self.members.length()
  while start < stop {
    let mid = start + (stop - start) / 2
    let (key, geometry) = self.members[mid]
    if key == id {
      return Some(geometry)
    }
    if key < id {
      start = mid + 1
    } else {
      stop = mid
    }
  }
  None
}

///|
/// Rebuild a distinct, writable index. Import preserves the recorded version;
/// use RegionIndex::restore instead to revert a live index monotonically.
pub fn RegionSnapshot::build_index(
  self : RegionSnapshot,
  capacity~ : Int32 = 8,
) -> RegionIndex raise RevisionError {
  let index = RegionIndex::new(capacity~) catch {
    _ => raise InvalidSnapshot("index capacity must be in 4..128")
  }
  for item in self.members {
    let (id, geometry) = item
    index.insert(id, geometry) catch {
      _ => raise InvalidSnapshot("cannot index region \{id}")
    }
  }
  if !index.validate().is_empty() {
    raise InvalidSnapshot("inconsistent restored index")
  }
  index.revision = self.revision
  index
}

///|
// Representation changes are significant: component, ring and edge indices
// appear in query witnesses. A rotated or reversed ring can change them.
fn revision_same_shape(a : MultiPolygon?, b : MultiPolygon?) -> Bool {
  match (a, b) {
    (None, None) => true
    (Some(left), Some(right)) => {
      if left.polygons.length() != right.polygons.length() {
        return false
      }
      for i, polygon in left.polygons {
        let other = right.polygons[i]
        if polygon.bounds != other.bounds ||
          polygon.shell != other.shell ||
          polygon.holes != other.holes {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
// Linear merge over sorted IDs. If one side runs out, the next ID on the
// other side is the first mismatch, even at Int32's signed extremes.
fn revision_first_mismatch(a : RegionSnapshot, b : RegionSnapshot) -> Int32? {
  let shared = a.length().min(b.length())
  for i in 0..<shared {
    let (x, left) = a.members[i]
    let (y, right) = b.members[i]
    if x != y {
      return Some(x.min(y))
    }
    if !revision_same_shape(Some(left), Some(right)) {
      return Some(x)
    }
  }
  if shared < a.length() {
    return Some(a.members[shared].0)
  }
  if shared < b.length() {
    return Some(b.members[shared].0)
  }
  None
}

///|
/// Compare all IDs and ordered coordinates, ignoring the revision number.
pub fn RegionSnapshot::same_content(
  self : RegionSnapshot,
  other : RegionSnapshot,
) -> Bool {
  revision_first_mismatch(self, other) is None
}

///|
fn RegionIndex::require_revision(
  self : RegionIndex,
  expected : Int32,
) -> Unit raise RevisionError {
  if expected != self.revision {
    raise StaleRevision(expected, self.revision)
  }
}

///|
// The existing batch API owns the commit point and post-stage invariants.
// Preserve a typed conflict and make the failing batch position actionable.
fn revision_commit(
  index : RegionIndex,
  changes : Array[RegionChange],
  expected_revision : Int32,
) -> Int32 raise RevisionError {
  index.apply_batch(changes, expected_revision~) catch {
    RevisionConflict(expected, actual) => raise StaleRevision(expected, actual)
    InvalidBatch(message) => raise EditFailure(message)
    ChangeRejected(position, message) =>
      raise EditFailure("change \{position}: \{message}")
  }
}
