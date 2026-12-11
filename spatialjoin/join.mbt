///|
#derive(Debug)
pub(all) suberror JoinError {
  InvalidSample(Int32, String)
  InvalidPointCollection(String)
  InvalidPriority(String)
  WeightOverflow
}

///|
#derive(Debug, Eq)
pub(all) struct Sample {
  id : Int32
  point : @geo.Point
  weight : Double
}

///|
/// Priority selects the first listed matching ID on overlap. A tie with no
/// listed winner stays unassigned. Unique matches never need a tie-breaker.
#derive(Debug, Eq)
pub(all) enum Assignment {
  AllMatches
  UniqueOnly
  Priority(Array[Int32])
}

///|
#derive(Debug, Eq)
pub(all) enum Disposition {
  Unmatched
  Assigned
  Multiple
  Resolved
  Ambiguous
}

///|
#derive(Debug, Eq)
pub(all) struct Allocation {
  sample : Sample
  disposition : Disposition
  hits : Array[Int32]
  assigned : Array[Int32]
  boundaries : Array[Int32]
}

///|
#derive(Debug, Eq)
pub(all) struct RegionTotal {
  id : Int32
  count : Int32
  boundary_count : Int32
  weight : Double
}

///|
/// Rows follow input order. Totals use ascending region ID and include
/// regions with no assignments. Input weights are counted once per row,
/// whereas an AllMatches row may contribute to more than one region.
#derive(Debug)
pub(all) struct JoinReport {
  revision : Int32
  rows : Array[Allocation]
  totals : Array[RegionTotal]
  input_weight : Double
  unassigned_weight : Double
  unmatched : Int32
  ambiguous : Int32
  overlapping : Int32
  candidates : Int64
  entries_tested : Int64
  nodes_visited : Int64
}

///|
priv struct Accumulator {
  mut sum : Double
  mut correction : Double
  mut count : Int32
  mut edges : Int32
}

///|
fn Accumulator::empty() -> Accumulator {
  { sum: 0.0, correction: 0.0, count: 0, edges: 0, }
}

///|
// Kahan summation limits small-order drift for loads with very different
// magnitudes. Do not let overflow silently become a JSON null.
fn Accumulator::add(
  self : Accumulator,
  weight : Double,
  edge : Bool,
) -> Unit raise JoinError {
  let delta = weight - self.correction
  let next = self.sum + delta
  if !next.is_finite() {
    raise WeightOverflow
  }
  self.correction = next - self.sum - delta
  self.sum = next
  self.count += 1
  if edge {
    self.edges += 1
  }
}

///|
fn ranks(
  policy : Assignment,
  groups : Map[Int32, Accumulator],
) -> Map[Int32, Int32] raise JoinError {
  let table : Map[Int32, Int32] = Map([])
  if policy is Priority(order) {
    if order.is_empty() {
      raise InvalidPriority("priority requires at least one region")
    }
    for pos, id in order {
      if !groups.contains(id) {
        raise InvalidPriority("unknown priority region: \{id}")
      }
      if table.contains(id) {
        raise InvalidPriority("duplicate priority region: \{id}")
      }
      table[id] = pos
    }
  }
  table
}

///|
fn select(
  hits : Array[Int32],
  policy : Assignment,
  priority : Map[Int32, Int32],
) -> (Disposition, Array[Int32]) {
  if hits.is_empty() {
    return (Unmatched, [])
  }
  if hits.length() == 1 {
    return (Assigned, hits.copy())
  }
  match policy {
    AllMatches => (Multiple, hits.copy())
    UniqueOnly => (Ambiguous, [])
    Priority(_) => {
      let mut winner = None
      let mut best = priority.length()
      for id in hits {
        if priority.get(id) is Some(rank) && rank < best {
          best = rank
          winner = Some(id)
        }
      }
      match winner {
        None => (Ambiguous, [])
        Some(id) => (Resolved, [id])
      }
    }
  }
}

///|
/// Join points to a single revision. Nonnegative finite weights and distinct
/// sample IDs are checked even for points outside every region. The caller's
/// arrays, samples and index are never modified.
pub fn allocate(
  index : @geo.RegionIndex,
  samples : Array[Sample],
  assignment~ : Assignment = AllMatches,
  include_boundary~ : Bool = true,
  rule~ : @geo.FillRule = EvenOdd,
) -> JoinReport raise JoinError {
  let groups : Map[Int32, Accumulator] = Map([])
  let ids = index.ids()
  for id in ids {
    groups[id] = Accumulator::empty()
  }
  let priority = ranks(assignment, groups)
  let input = Accumulator::empty()
  let pending = Accumulator::empty()
  let seen : Map[Int32, Bool] = Map([])
  for position, sample in samples {
    if seen.contains(sample.id) {
      raise InvalidSample(position, "duplicate point id: \{sample.id}")
    }
    seen[sample.id] = true
    if !sample.weight.is_finite() || sample.weight < 0.0 {
      raise InvalidSample(position, "weight must be finite and nonnegative")
    }
    input.add(sample.weight, false)
  }
  let rows = []
  let mut unmatched = 0
  let mut ambiguous = 0
  let mut overlapping = 0
  let mut candidates = 0L
  let mut entries = 0L
  let mut nodes = 0L
  for sample in samples {
    let result = index.query_point(sample.point, include_boundary~, rule~)
    candidates += result.candidates.to_int64()
    entries += result.entries_tested.to_int64()
    nodes += result.nodes_visited.to_int64()
    if result.hits.length() > 1 {
      overlapping += 1
    }
    let (disposition, assigned) = select(result.hits, assignment, priority)
    match disposition {
      Unmatched => unmatched += 1
      Ambiguous => ambiguous += 1
      _ => ()
    }
    if assigned.is_empty() {
      pending.add(sample.weight, false)
    }
    let boundaries : Array[Int32] = []
    // Both streams are in ascending ID order. This also records boundary
    // evidence when the requested policy excludes it from hits.
    let mut next = 0
    for decision in result.decisions {
      let boundary = decision.location == @geo.OnBoundary
      if boundary {
        boundaries.push(decision.id)
      }
      if next < assigned.length() && assigned[next] == decision.id {
        groups[decision.id].add(sample.weight, boundary)
        next += 1
      }
    }
    rows.push(Allocation::{
      sample,
      disposition,
      hits: result.hits,
      assigned,
      boundaries,
    })
  }
  let totals = ids.map(fn(id) {
    let group = groups[id]
    RegionTotal::{
      id,
      count: group.count,
      boundary_count: group.edges,
      weight: group.sum,
    }
  })
  {
    revision: index.revision(),
    rows,
    totals,
    input_weight: input.sum,
    unassigned_weight: pending.sum,
    unmatched,
    ambiguous,
    overlapping,
    candidates,
    entries_tested: entries,
    nodes_visited: nodes,
  }
}
