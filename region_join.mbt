///|
/// One pair of intersecting filled regions. Boundary evidence is on the
/// left-hand component. Ordering and component numbering follow query_shape.
#derive(Debug, Eq)
pub(all) struct RegionPair {
  left_id : Int32
  right_id : Int32
  left_component : Int32
  right_component : Int32
  kind : ContactKind
  left_boundary : BoundaryWitness?
}

///|
#derive(Debug)
pub(all) struct RegionJoinReport {
  left_revision : Int32
  right_revision : Int32
  node_pairs_visited : Int32
  entry_pairs_tested : Int32
  candidates : Int32
  pairs : Array[RegionPair]
}

///|
// When the two trees have different heights, split only the taller side
// until both nodes are leaves. Pair each leaf against only overlapping
// subtrees on the other side.
priv struct RegionNodePair {
  left : RNode
  right : RNode
  diagonal : Bool
}

///|
fn RegionNodePair::expand(
  self : RegionNodePair,
  pending : Array[RegionNodePair],
) -> Unit {
  let left = self.left
  let right = self.right
  if left.leaf {
    for child in right.children {
      if left.bounds.intersects(child.bounds) {
        pending.push({ left, right: child, diagonal: false, })
      }
    }
    return
  }
  if right.leaf {
    for child in left.children {
      if child.bounds.intersects(right.bounds) {
        pending.push({ left: child, right, diagonal: false, })
      }
    }
    return
  }
  for i, a in left.children {
    // For a self-join visit each sibling pair just once. Only matching
    // child indices on the diagonal continue as a self-join subproblem.
    let first = if self.diagonal { i } else { 0 }
    for j in first..<right.children.length() {
      let b = right.children[j]
      if a.bounds.intersects(b.bounds) {
        pending.push({ left: a, right: b, diagonal: self.diagonal && i == j, })
      }
    }
  }
}

///|
fn confirm_region_pair(
  left : RegionIndex,
  right : RegionIndex,
  left_id : Int32,
  right_id : Int32,
) -> RegionPair? {
  guard left.regions.get(left_id) is Some(a) &&
    right.regions.get(right_id) is Some(b) else {
    return None
  }
  for part, polygon in b.polygons {
    let probe = AreaProbe(polygon)
    if probe.contact(left_id, part, a) is Some(evidence) {
      return Some({
        left_id,
        right_id,
        left_component: evidence.component,
        right_component: part,
        kind: evidence.kind,
        left_boundary: evidence.boundary,
      })
    }
  }
  None
}

///|
fn join_regions(
  left : RegionIndex,
  right : RegionIndex,
  diagonal : Bool,
) -> RegionJoinReport {
  let pending : Array[RegionNodePair] = []
  if left.tree.root is Some(a) &&
    right.tree.root is Some(b) &&
    a.bounds.intersects(b.bounds) {
    pending.push({ left: a, right: b, diagonal, })
  }
  let pairs : Array[RegionPair] = []
  let mut nodes = 0
  let mut entries = 0
  let mut candidates = 0
  while pending.pop() is Some(job) {
    nodes += 1
    if !job.left.leaf || !job.right.leaf {
      job.expand(pending)
      continue
    }
    for i, a in job.left.entries {
      if !job.right.bounds.intersects(a.bounds) {
        continue
      }
      let first = if job.diagonal { i + 1 } else { 0 }
      for j in first..<job.right.entries.length() {
        let b = job.right.entries[j]
        entries += 1
        if !a.bounds.intersects(b.bounds) {
          continue
        }
        candidates += 1
        // Normalize pair orientation before choosing the edge witness.
        let hit = if diagonal && a.id > b.id {
          confirm_region_pair(left, right, b.id, a.id)
        } else {
          confirm_region_pair(left, right, a.id, b.id)
        }
        if hit is Some(pair) {
          pairs.push(pair)
        }
      }
    }
  }
  pairs.sort_by(fn(a, b) {
    if a.left_id == b.left_id {
      a.right_id.compare(b.right_id)
    } else {
      a.left_id.compare(b.left_id)
    }
  })
  {
    left_revision: left.revision,
    right_revision: right.revision,
    node_pairs_visited: nodes,
    entry_pairs_tested: entries,
    candidates,
    pairs,
  }
}

///|
/// Join two layers by nonempty closed intersection. Equal numeric IDs in
/// different layers remain distinct. Passing self returns ordered pairs,
/// including each region with itself.
pub fn RegionIndex::join_regions(
  self : RegionIndex,
  other : RegionIndex,
) -> RegionJoinReport {
  join_regions(self, other, false)
}

///|
/// Within one layer, report each distinct intersecting pair once (left < right).
/// Shared walls count, so this is not a positive-area overlap test.
pub fn RegionIndex::intersecting_pairs(self : RegionIndex) -> RegionJoinReport {
  join_regions(self, self, true)
}
