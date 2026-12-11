///|
#derive(Debug)
pub(all) suberror SpatialQueryError {
  InvalidSpatialQuery(String)
}

///|
/// Inside a filled polygon the distance is zero and boundary is absent.
/// Outside, boundary identifies a minimizing edge, including edges of holes.
#derive(Debug, Eq)
pub(all) struct NearestRegion {
  id : Int32
  distance : Double
  location : Location
  component : Int32
  boundary : BoundaryWitness?
}

///|
/// candidates counts entries whose actual region geometry was examined.
#derive(Debug)
pub(all) struct NearestReport {
  revision : Int32
  nodes_visited : Int32
  entries_tested : Int32
  candidates : Int32
  hits : Array[NearestRegion]
}

///|
#derive(Debug, Eq)
pub(all) struct NearestBox {
  entry : SpatialEntry
  distance : Double
}

///|
#derive(Debug)
pub(all) struct NearestBoxReport {
  nodes_visited : Int32
  entries_tested : Int32
  hits : Array[NearestBox]
}

///|
/// Euclidean distance to the closed rectangle, including point and line boxes.
pub fn BBox::distance_to_point(self : BBox, point : Point) -> Double {
  let x = point.x.clamp(min=self.min_x, max=self.max_x)
  let y = point.y.clamp(min=self.min_y, max=self.max_y)
  hypot(point.x - x, point.y - y)
}

///|
// The L-infinity gap bounds the distance from below. It uses only a coordinate
// difference and comparisons, avoiding a rounded square root in pruning.
// Use the same bound as a floor on returned edge distances.
fn proximity_bound(box : BBox, p : Point) -> Double {
  let dx = (box.min_x - p.x).max(p.x - box.max_x)
  let dy = (box.min_y - p.y).max(p.y - box.max_y)
  dx.max(dy).max(0.0)
}

///|
fn proximity_ring(shape : Polygon, ring : Int32) -> Array[Point] {
  if ring == 0 {
    shape.shell
  } else {
    shape.holes[ring - 1]
  }
}

///|
fn proximity_polygon(
  id : Int32,
  part : Int32,
  shape : Polygon,
  point : Point,
) -> NearestRegion {
  let location = shape.locate(point)
  if location.location != Outside {
    return {
      id,
      distance: 0.0,
      location: location.location,
      component: part,
      boundary: location.boundary,
    }
  }
  let mut closest : BoundaryWitness = {
    ring: 0,
    edge: 0,
    segment: edge_at(shape.shell, 0),
  }
  let mut best = point_segment_distance(point, closest.segment)
  for ring in 0..<(shape.holes.length() + 1) {
    let vertices = proximity_ring(shape, ring)
    let first = if ring == 0 { 1 } else { 0 }
    for edge in first..<vertices.length() {
      let segment = edge_at(vertices, edge)
      if proximity_bound(segment_envelope(segment), point) > best {
        continue
      }
      let d = point_segment_distance(point, segment)
      if d < best {
        closest = { ring, edge, segment, }
        best = d
      }
    }
  }
  {
    id,
    // An exterior point must not enter a zero-radius query when the positive
    // mathematical distance rounds down to zero at the subnormal limit.
    distance: best
    .max(proximity_bound(shape.bounds, point))
    .max(1UL.reinterpret_as_double()),
    location: Outside,
    component: part,
    boundary: Some(closest),
  }
}

///|
/// Euclidean distance to the filled set. A point inside a hole is outside.
pub fn Polygon::distance_to_point(self : Polygon, p : Point) -> Double {
  proximity_polygon(0, 0, self, p).distance
}

///|
fn proximity_shape(
  id : Int32,
  shape : MultiPolygon,
  point : Point,
) -> NearestRegion? {
  let mut best : NearestRegion? = None
  for i, polygon in shape.polygons {
    if best is Some(previous) &&
      proximity_bound(polygon.bounds, point) > previous.distance {
      continue
    }
    let item = proximity_polygon(id, i, polygon, point)
    if item.location != Outside {
      return Some(item)
    }
    match best {
      None => best = Some(item)
      Some(previous) =>
        if item.distance < previous.distance {
          best = Some(item)
        }
    }
  }
  best
}

///|
/// Empty shapes have no finite nearest point.
pub fn MultiPolygon::distance_to_point(
  self : MultiPolygon,
  p : Point,
) -> Double? {
  proximity_shape(0, self, p).map(fn(hit) { hit.distance })
}

///|
// A min-heap for unexplored boxes and a bounded max-heap for accepted results.
// The comparator argument keeps the two heap policies explicit at call sites.
fn[T] proximity_push(
  heap : Array[T],
  value : T,
  higher : (T, T) -> Bool,
) -> Unit {
  let mut slot = heap.length()
  heap.push(value)
  while slot > 0 {
    let parent = (slot - 1) / 2
    if !higher(heap[slot], heap[parent]) {
      break
    }
    heap.swap(slot, parent)
    slot = parent
  }
}

///|
fn[T] proximity_pop(heap : Array[T], higher : (T, T) -> Bool) -> T? {
  guard heap.pop() is Some(tail) else { return None }
  if heap.is_empty() {
    return Some(tail)
  }
  let result = heap[0]
  heap[0] = tail
  let mut slot = 0
  while slot < heap.length() / 2 {
    let left = slot * 2 + 1
    let right = left + 1
    let child = if right < heap.length() && higher(heap[right], heap[left]) {
      right
    } else {
      left
    }
    if !higher(heap[child], heap[slot]) {
      break
    }
    heap.swap(slot, child)
    slot = child
  }
  Some(result)
}

///|
priv enum ProximitySource {
  Node(RNode)
  Entry(SpatialEntry)
}

///|
priv struct ProximityTask {
  lower : Double
  source : ProximitySource
}

///|
fn closer_task(a : ProximityTask, b : ProximityTask) -> Bool {
  a.lower < b.lower
}

///|
priv struct ProximityItem[T] {
  distance : Double
  id : Int32
  value : T
}

///|
fn[T] compare_proximity(a : ProximityItem[T], b : ProximityItem[T]) -> Int32 {
  let by_distance = a.distance.compare(b.distance)
  if by_distance == 0 {
    a.id.compare(b.id)
  } else {
    by_distance
  }
}

///|
fn[T] worse_item(a : ProximityItem[T], b : ProximityItem[T]) -> Bool {
  compare_proximity(a, b) > 0
}

///|
priv struct ProximityResult[T] {
  visited : Int32
  tested : Int32
  examined : Int32
  items : Array[T]
}

///|
// Pop in lower-bound order across *both* nodes and entries, so a leaf full
// of broad envelopes cannot cause a premature stop after merely finding k IDs.
fn[T] proximity_search(
  tree : RTree,
  point : Point,
  k : Int32,
  limit : Double?,
  refine : (SpatialEntry) -> (Double, T)?,
) -> ProximityResult[T] raise SpatialQueryError {
  if k <= 0 {
    raise InvalidSpatialQuery("k must be positive")
  }
  if limit is Some(radius) && (!radius.is_finite() || radius < 0.0) {
    raise InvalidSpatialQuery("max distance must be finite and nonnegative")
  }
  // Each coordinate is bounded by 1e100, so a diagonal spans < 3e100.
  let mut threshold = limit.unwrap_or(3.0e100)
  let queue : Array[ProximityTask] = []
  let results : Array[ProximityItem[T]] = []
  let mut visited = 0
  let mut tested = 0
  let mut examined = 0
  if tree.root is Some(root) {
    queue.push({
      lower: proximity_bound(root.bounds, point),
      source: Node(root),
    })
  }
  while proximity_pop(queue, closer_task) is Some(task) {
    // Equality remains eligible: a smaller ID at the same distance can win.
    if task.lower > threshold {
      break
    }
    match task.source {
      Node(node) => {
        visited += 1
        if node.leaf {
          for entry in node.entries {
            tested += 1
            let lower = proximity_bound(entry.bounds, point)
            if lower <= threshold {
              proximity_push(
                queue,
                { lower, source: Entry(entry), },
                closer_task,
              )
            }
          }
        } else {
          for child in node.children {
            let lower = proximity_bound(child.bounds, point)
            if lower <= threshold {
              proximity_push(
                queue,
                { lower, source: Node(child), },
                closer_task,
              )
            }
          }
        }
      }
      Entry(entry) => {
        examined += 1
        guard refine(entry) is Some((distance, value)) else { continue }
        if distance > threshold {
          continue
        }
        let hit = { distance, id: entry.id, value, }
        if results.length() == k {
          if compare_proximity(hit, results[0]) >= 0 {
            continue
          }
          ignore(proximity_pop(results, worse_item))
        }
        proximity_push(results, hit, worse_item)
        if results.length() == k {
          threshold = results[0].distance
        }
      }
    }
  }
  results.sort_by(compare_proximity)
  { visited, tested, examined, items: results.map(fn(hit) { hit.value }), }
}

///|
/// At most k boxes, ordered by Euclidean distance then ascending signed ID.
/// This is an envelope search. For actual filled areas use RegionIndex::nearest.
pub fn RTree::nearest_boxes(
  self : RTree,
  point : Point,
  k : Int32,
  max_distance? : Double,
) -> NearestBoxReport raise SpatialQueryError {
  let result = proximity_search(self, point, k, max_distance, fn(entry) {
    let distance = entry.bounds.distance_to_point(point)
    Some((distance, NearestBox::{ entry, distance, }))
  })
  {
    hits: result.items,
    entries_tested: result.tested,
    nodes_visited: result.visited,
  }
}

///|
/// At most k regions within an optional inclusive Euclidean distance.
/// Ties use ascending signed ID. Every indexed region appears at most once.
pub fn RegionIndex::nearest(
  self : RegionIndex,
  point : Point,
  k : Int32,
  max_distance? : Double,
) -> NearestReport raise SpatialQueryError {
  let result = proximity_search(self.tree, point, k, max_distance, fn(entry) {
    guard self.regions.get(entry.id) is Some(shape) else { return None }
    proximity_shape(entry.id, shape, point).map(fn(hit) { (hit.distance, hit) })
  })
  {
    revision: self.revision,
    nodes_visited: result.visited,
    entries_tested: result.tested,
    candidates: result.examined,
    hits: result.items,
  }
}

///|
/// All regions whose distance to point is at most radius, including equality.
pub fn RegionIndex::within_radius(
  self : RegionIndex,
  point : Point,
  radius : Double,
) -> NearestReport raise SpatialQueryError {
  self.nearest(point, self.length().max(1), max_distance=radius)
}

///|
fn segment_envelope(segment : Segment) -> BBox {
  {
    min_x: segment.start.x.min(segment.end.x),
    min_y: segment.start.y.min(segment.end.y),
    max_x: segment.start.x.max(segment.end.x),
    max_y: segment.start.y.max(segment.end.y),
  }
}
