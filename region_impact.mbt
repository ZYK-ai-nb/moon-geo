///|
/// None represents an absent region or a point outside the filled shape.
/// Boundary evidence remains observable even if the hit policy excludes it.
#derive(Debug, Eq)
pub(all) struct RegionTransition {
  id : Int32
  before : RegionDecision?
  after : RegionDecision?
}

///|
/// Input position is preserved, including repeated points. Before/after
/// lists contain every hit, not just those touched by the edit.
#derive(Debug, Eq)
pub(all) struct PointImpact {
  sample : Int32
  point : Point
  before : Array[Int32]
  after : Array[Int32]
  added : Array[Int32]
  removed : Array[Int32]
  transitions : Array[RegionTransition]
}

///|
#derive(Debug)
pub(all) struct ImpactReport {
  before_revision : Int32
  after_revision : Int32
  points_tested : Int32
  points_refined : Int32
  candidates : Int32
  entries_tested : Int32
  nodes_visited : Int32
  changes : Array[PointImpact]
}

///|
/// Per-region lists of input sample positions. Boundary changes include
/// changes to the witness, even if the inclusion policy keeps a hit.
#derive(Debug, Eq)
pub(all) struct RegionImpact {
  id : Int32
  gained : Array[Int32]
  lost : Array[Int32]
  boundary_changes : Array[Int32]
  changed_samples : Array[Int32]
}

///|
/// Prepared, read-only comparison of two logical states for repeated sets
/// of point observations. Two footprint trees avoid a false-positive corridor
/// between the old and new locations of a region moved a long distance.
struct ImpactPlan {
  before : RegionIndex
  after : RegionIndex
  target_revision : Int32
  old_footprint : RTree
  new_footprint : RTree
}

///|
fn revision_footprint(
  patch : RegionPatch,
  old : Bool,
  capacity : Int32,
) -> RTree raise RevisionError {
  let tree = RTree::new(capacity~) catch {
    _ => raise InvalidSnapshot("index capacity must be in 4..128")
  }
  for edit in patch.deltas {
    let geometry = if old { edit.before() } else { edit.after() }
    if geometry is Some(region) {
      guard region.bounds() is Some(bounds) else {
        raise InvalidSnapshot("empty region in change footprint")
      }
      tree.insert(edit.id(), bounds) catch {
        _ => raise InvalidSnapshot("cannot index change footprint")
      }
    }
  }
  tree
}

///|
/// Compile a comparison for several input batches. A snapshot is rebuilt
/// once and remains isolated from every subsequent live edit.
pub fn ImpactPlan::new(
  before : RegionSnapshot,
  after : RegionSnapshot,
  capacity~ : Int32 = 8,
) -> ImpactPlan raise RevisionError {
  let patch = before.diff(after)
  let old_footprint = revision_footprint(patch, true, capacity)
  let new_footprint = revision_footprint(patch, false, capacity)
  let old_index = before.build_index(capacity~)
  let new_index = if patch.deltas.is_empty() {
    old_index
  } else {
    after.build_index(capacity~)
  }
  {
    before: old_index,
    after: new_index,
    target_revision: after.revision,
    old_footprint,
    new_footprint,
  }
}

///|
// Both query results are already sorted and have no duplicate IDs.
fn revision_only_left(
  left : Array[Int32],
  right : Array[Int32],
) -> Array[Int32] {
  let result = []
  let mut cursor = 0
  for id in left {
    while cursor < right.length() && right[cursor] < id {
      cursor += 1
    }
    if cursor == right.length() || right[cursor] != id {
      result.push(id)
    }
  }
  result
}

///|
// Outside candidates are envelope details, not membership changes. Discard
// those entries before comparing witnesses on the two sorted streams.
fn revision_transitions(
  before : Array[RegionDecision],
  after : Array[RegionDecision],
) -> Array[RegionTransition] {
  let transitions = []
  let mut i = 0
  let mut j = 0
  while i < before.length() || j < after.length() {
    if i < before.length() && before[i].location == Outside {
      i += 1
      continue
    }
    if j < after.length() && after[j].location == Outside {
      j += 1
      continue
    }
    if j == after.length() ||
      (i < before.length() && before[i].id < after[j].id) {
      let old = before[i]
      transitions.push({ id: old.id, before: Some(old), after: None, })
      i += 1
    } else if i == before.length() || after[j].id < before[i].id {
      let new_value = after[j]
      transitions.push({
        id: new_value.id,
        before: None,
        after: Some(new_value),
      })
      j += 1
    } else {
      let old = before[i]
      let new_value = after[j]
      if old != new_value {
        transitions.push({
          id: old.id,
          before: Some(old),
          after: Some(new_value),
        })
      }
      i += 1
      j += 1
    }
  }
  transitions
}

///|
/// Work counters saturate at Int32.max instead of silently becoming
/// negative on unusually large comparisons.
fn impact_sum(left : Int32, right : Int32) -> Int32 {
  if right > 2147483647 - left {
    2147483647
  } else {
    left + right
  }
}

///|
/// Query a chunk of points. For points outside both changed footprints, full
/// old/new queries are skipped. Aggregate counters cover the actual work:
/// candidates count precise region tests, while node and entry counts include
/// the footprint trees. Duplicate samples are treated as separate observations.
pub fn ImpactPlan::evaluate(
  self : ImpactPlan,
  points : Array[Point],
  include_boundary~ : Bool = true,
  rule~ : FillRule = EvenOdd,
) -> ImpactReport {
  let changes = []
  let mut entries_tested = 0
  let mut nodes_visited = 0
  let mut points_refined = 0
  let mut candidates = 0
  for sample, point in points {
    let box : BBox = {
      min_x: point.x,
      min_y: point.y,
      max_x: point.x,
      max_y: point.y,
    }
    let old = self.old_footprint.query(box)
    entries_tested = impact_sum(entries_tested, old.entries_tested)
    nodes_visited = impact_sum(nodes_visited, old.nodes_visited)
    if old.entries.is_empty() {
      let incoming = self.new_footprint.query(box)
      entries_tested = impact_sum(entries_tested, incoming.entries_tested)
      nodes_visited = impact_sum(nodes_visited, incoming.nodes_visited)
      if incoming.entries.is_empty() {
        continue
      }
    }
    points_refined += 1
    let before = self.before.query_point(point, include_boundary~, rule~)
    let after = self.after.query_point(point, include_boundary~, rule~)
    for report in [before, after] {
      entries_tested = impact_sum(entries_tested, report.entries_tested)
      nodes_visited = impact_sum(nodes_visited, report.nodes_visited)
      candidates = impact_sum(candidates, report.candidates)
    }
    let transitions = revision_transitions(before.decisions, after.decisions)
    if !transitions.is_empty() {
      changes.push({
        sample,
        point,
        before: before.hits,
        after: after.hits,
        added: revision_only_left(after.hits, before.hits),
        removed: revision_only_left(before.hits, after.hits),
        transitions,
      })
    }
  }
  {
    before_revision: self.before.revision,
    after_revision: self.target_revision,
    points_tested: points.length(),
    points_refined,
    candidates,
    entries_tested,
    nodes_visited,
    changes,
  }
}

///|
/// Convenience entry for a single sample batch. Reuse ImpactPlan for chunks.
pub fn RegionSnapshot::impact(
  self : RegionSnapshot,
  after : RegionSnapshot,
  points : Array[Point],
  include_boundary~ : Bool = true,
  rule~ : FillRule = EvenOdd,
) -> ImpactReport raise RevisionError {
  ImpactPlan::new(self, after).evaluate(points, include_boundary~, rule~)
}

///|
fn revision_on_boundary(decision : RegionDecision?) -> Bool {
  match decision {
    Some(value) => value.location == OnBoundary
    None => false
  }
}

///|
/// Invert a point-oriented report into per-region sample lists. No additional
/// geometry queries are made, and sample order follows the input order.
pub fn ImpactReport::by_region(self : ImpactReport) -> Array[RegionImpact] {
  let groups : Map[Int32, RegionImpact] = Map([])
  for sample in self.changes {
    let mut add = 0
    let mut drop = 0
    for event in sample.transitions {
      let id = event.id
      let group = match groups.get(id) {
        Some(group) => group
        None => {
          let fresh : RegionImpact = {
            id,
            gained: [],
            lost: [],
            boundary_changes: [],
            changed_samples: [],
          }
          groups[id] = fresh
          fresh
        }
      }
      group.changed_samples.push(sample.sample)
      if add < sample.added.length() && sample.added[add] == id {
        group.gained.push(sample.sample)
        add += 1
      }
      if drop < sample.removed.length() && sample.removed[drop] == id {
        group.lost.push(sample.sample)
        drop += 1
      }
      if revision_on_boundary(event.before) || revision_on_boundary(event.after) {
        group.boundary_changes.push(sample.sample)
      }
    }
  }
  let result = groups.values().to_array()
  result.sort_by_key(group => group.id)
  result
}
