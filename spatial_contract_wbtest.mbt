///|
fn spatial_layer() -> RegionIndex raise GeoError {
  let layer = RegionIndex::new(capacity=4)
  let block = Polygon::new(square(0.0, 0.0, 10.0), holes=[square(2.0, 2.0, 6.0)])
  layer.insert_polygon(10, block)
  return layer
}

///|
test "nearest region refines holes and component gaps, not just boxes" {
  let layer = spatial_layer()
  layer.insert(
    7,
    MultiPolygon::new([
      Polygon::new(square(-5.0, 4.0, 1.0)),
      Polygon::new(square(7.0, 4.0, 1.0)),
    ]),
  )
  layer.insert_polygon(-4, Polygon::new(square(2.0, 4.0, 1.0)))
  let p = tp(5.0, 5.0)
  let nearest = layer.nearest(p, 3)
  assert_eq(nearest.revision, 3)
  assert_eq(nearest.hits.map(h => h.id), [-4, 7, 10])
  assert_eq(nearest.hits.map(h => h.distance), [2.0, 2.0, 3.0])
  assert_eq(nearest.hits[1].component, 1)
  guard nearest.hits[2].boundary is Some(edge) else { fail("hole") }
  assert_eq(edge.ring, 1)
  assert_eq(edge.edge, 0)
  assert_eq(layer.nearest(p, 1).hits[0].id, -4)
  assert_eq(layer.nearest(p, 5, max_distance=1.9).hits.length(), 0)
  assert_eq(layer.within_radius(p, 2.0).hits.map(h => h.id), [-4, 7])
  assert_eq(layer.within_radius(p, 0.0).hits.length(), 0)
  assert_eq(layer.nearest(tp(1.0, 1.0), 1).hits[0].location, Inside)
  assert_eq(layer.nearest(tp(5.0, 2.0), 1).hits[0].location, OnBoundary)
  assert_eq(MultiPolygon::new([]).distance_to_point(p), None)
}

///|
test "nearest search uses a bounded frontier and preserves signed tie order" {
  let layer = RegionIndex::new(capacity=4)
  for i in 0..<100 {
    layer.insert_polygon(
      100 - i,
      Polygon::new(square((i * 10).to_double(), 0.0, 1.0)),
    )
  }
  let near = layer.nearest(tp(0.5, 0.5), 1)
  assert_eq(near.hits[0].id, 100)
  assert_true(near.nodes_visited < layer.stats().nodes)
  assert_true(near.candidates < layer.length())
  let tied = layer.nearest(tp(5.5, 0.5), 1)
  assert_eq(tied.hits[0].id, 99)
  assert_eq(tied.hits[0].distance, 4.5)
  assert_true(layer.remove(99))
  assert_eq(layer.nearest(tp(5.5, 0.5), 1).hits[0].id, 100)
  let empty = RegionIndex::new()
  assert_eq(empty.within_radius(tp(0.0, 0.0), 100.0).hits.length(), 0)
}

///|
test "nearest boxes and regions match a linear model after dynamic changes" {
  let layer = RegionIndex::new(capacity=5)
  let active : Map[Int32, BBox] = Map([])
  for step in 0..<160 {
    let id = step * 37 % 59 - 29
    let x = (step * 7 % 17 - 8).to_double()
    let y = (step * 11 % 31 - 15).to_double()
    let box = BBox::new(x, y, x + 2.0, y + 2.0)
    let shape = MultiPolygon::from_polygon(Polygon::new(square(x, y, 2.0)))
    if !active.contains(id) {
      layer.insert(id, shape)
      active[id] = box
    } else if step % 2 == 0 {
      assert_true(layer.remove(id))
      active.remove(id)
    } else {
      assert_true(layer.replace(id, shape))
      active[id] = box
    }
    let point = tp(y, x)
    let expected : Array[(Double, Int32)] = []
    for key, bounds in active {
      let dx = (bounds.min_x - point.x).max(point.x - bounds.max_x).max(0.0)
      let dy = (bounds.min_y - point.y).max(point.y - bounds.max_y).max(0.0)
      let d2 = dx * dx + dy * dy
      if d2 <= 100.0 {
        expected.push((d2, key))
      }
    }
    expected.sort_by(fn(a, b) {
      if a.0 == b.0 {
        a.1.compare(b.1)
      } else {
        a.0.compare(b.0)
      }
    })
    let k = step % 7 + 1
    let hits = layer.nearest(point, k, max_distance=10.0).hits
    let boxes = layer.tree.nearest_boxes(point, k, max_distance=10.0).hits
    assert_eq(hits.length(), k.min(expected.length()))
    assert_eq(boxes.length(), hits.length())
    for i, h in hits {
      assert_eq(h.id, expected[i].1)
      assert_eq(boxes[i].entry.id, h.id)
      assert_true((h.distance - expected[i].0.sqrt()).abs() < 1.0e-12)
    }
  }
  assert_eq(layer.validate(), [])
}

///|
test "closed boxes reject hole interiors and include walls and degenerate lines" {
  let layer = spatial_layer()
  let hole = layer.query_box(BBox::new(3.0, 3.0, 7.0, 7.0))
  assert_eq(hole.candidates, 1)
  assert_eq(hole.hits, [])
  assert_eq(
    layer.query_box(BBox::new(2.0, 3.0, 2.0, 7.0)).contacts[0].kind,
    SharedEdge,
  )
  assert_eq(
    layer.query_box(BBox::new(2.0, 4.0, 2.0, 4.0)).contacts[0].kind,
    Touching,
  )
  assert_eq(layer.query_box(BBox::new(1.0, 4.0, 1.0, 4.0)).hits, [10])
  assert_eq(
    layer.query_box(BBox::new(1.0, 2.5, 1.5, 7.5)).contacts[0].kind,
    QueryVertexInside,
  )
  assert_eq(
    layer.query_box(BBox::new(-1.0, -1.0, 12.0, 12.0)).contacts[0].kind,
    RegionVertexInside,
  )
  assert_eq(layer.query_box(BBox::new(10.0, 10.0, 11.0, 11.0)).hits, [10])
  assert_eq(layer.query_shape(MultiPolygon::new([])).nodes_visited, 0)
}

///|
test "path witnesses retain the first true leg after false positives" {
  let layer = spatial_layer()
  let route = [tp(4.0, 4.0), tp(3.0, 4.0), tp(1.0, 4.0), tp(-1.0, 4.0)]
  let result = layer.query_path(route)
  assert_eq(result.hits, [10])
  assert_eq(result.candidates, 1)
  assert_eq(result.contacts[0].part, 1)
  assert_eq(result.contacts[0].kind.label(), "Crossing")
  guard result.contacts[0].boundary is Some(b) else { fail("boundary") }
  assert_eq(b.ring, 1)
  assert_eq(
    layer.query_path([tp(-1.0, 1.0), tp(1.0, -1.0)]).contacts[0].kind,
    Touching,
  )
  assert_eq(
    layer.query_path([tp(-1.0, -1.0), tp(11.0, 11.0)]).contacts[0].kind,
    InteriorPassage,
  )
  assert_eq(
    layer.query_path([tp(3.0, 2.0), tp(7.0, 2.0)]).contacts[0].kind,
    SharedEdge,
  )
}

///|
test "trace includes exact shell and hole crossings in either direction" {
  let layer = spatial_layer()
  for route in [[tp(-3.0, 5.0), tp(13.0, 5.0)], [tp(13.0, 5.0), tp(-3.0, 5.0)]] {
    let report = layer.trace_path(route)
    assert_eq(report.spans.length(), 2)
    assert_eq(report.spans.map(s => s.start_fraction), [3.0 / 16.0, 11.0 / 16.0])
    assert_eq(report.spans.map(s => s.end_fraction), [5.0 / 16.0, 13.0 / 16.0])
    assert_eq(report.spans.map(s => s.location), [Inside, Inside])
    assert_eq(report.spans[0].start_boundary.map(w => w.ring), Some(0))
    assert_eq(report.spans[0].end_boundary.map(w => w.ring), Some(1))
    assert_eq(report.spans[1].start_boundary.map(w => w.ring), Some(1))
    assert_eq(report.spans[1].end_boundary.map(w => w.ring), Some(0))
  }
}

///|
test "trace distinguishes grazing, overlap and a stationary leg" {
  let layer = spatial_layer()
  let grazing = layer.trace_path([tp(-1.0, 1.0), tp(1.0, -1.0)]).spans
  assert_eq(grazing.length(), 1)
  assert_eq(grazing[0].start_fraction, 0.5)
  assert_true(grazing[0].isolated)
  let rim = layer.trace_path([tp(1.0, 2.0), tp(9.0, 2.0)]).spans
  assert_eq(rim.map(s => s.location), [Inside, OnBoundary, Inside])
  assert_eq(rim[1].start_fraction, 0.125)
  assert_eq(rim[1].end_fraction, 0.875)
  let along = layer.trace_path([tp(3.0, 2.0), tp(6.0, 2.0)]).spans
  assert_eq(along.length(), 1)
  assert_eq(along[0].location, OnBoundary)
  assert_false(along[0].isolated)
  for p in [tp(1.0, 3.0), tp(0.0, 0.0)] {
    let spans = layer.trace_path([p, p]).spans
    assert_eq(spans.length(), 1)
    assert_false(spans[0].isolated)
    assert_eq(spans[0].start_fraction, 0.0)
    assert_eq(spans[0].end_fraction, 1.0)
  }
  assert_eq(layer.trace_path([tp(4.0, 4.0), tp(4.0, 4.0)]).spans, [])
}

///|
test "trace exact ordering survives two times rounding to the same Double" {
  let layer = RegionIndex::new()
  layer.insert_polygon(9, Polygon::new(square(0.0, 0.0, 1.0)))
  layer.insert_polygon(-9, Polygon::new(square(2.0, 0.0, 1.0)))
  let spans = layer.trace_path([tp(-1.0e90, 0.5), tp(1.0e90, 0.5)]).spans
  assert_eq(spans.map(s => s.id), [9, -9])
  for s in spans {
    assert_false(s.isolated)
    assert_eq(s.location, Inside)
    assert_eq(s.start_fraction, s.end_fraction)
  }
}

///|
test "corridor uses complete paths and circular caps, and classifies hole clearance" {
  let layer = spatial_layer()
  let path = [tp(-4.0, -2.0), tp(15.0, -2.0)]
  assert_eq(layer.query_corridor(path, 1.99).hits, [])
  assert_eq(layer.query_corridor(path, 2.0).hits[0].distance, 2.0)
  assert_eq(layer.query_corridor([tp(-3.0, -4.0), tp(-4.0, -4.0)], 4.9).hits, [])
  let rim = layer.query_corridor([tp(4.0, 4.0), tp(5.0, 4.0)], 2.0).hits
  assert_eq(rim[0].boundary.map(w => w.ring), Some(1))
  assert_eq(rim[0].distance, 2.0)
  let route = [tp(-3.0, 0.0), tp(-2.0, 0.0), tp(0.0, 0.0)]
  let best = layer.query_corridor(route, 3.0).hits
  assert_eq(best[0].part, 1)
  assert_eq(best[0].kind, Some(Touching))
  assert_eq(
    layer.query_corridor(route, 0.0).hits.map(h => h.id),
    layer.query_path(route).hits,
  )
}

///|
test "join handles same IDs in distinct layers, disjoint holes and unequal heights" {
  let a = spatial_layer()
  let b = RegionIndex::new(capacity=4)
  for i in 0..<67 {
    b.insert_polygon(i, Polygon::new(square((i - 10).to_double(), 4.0, 1.0)))
  }
  let pairs = a.join_regions(b).pairs
  let expected = [9, 10, 11, 12, 17, 18, 19, 20]
  assert_eq(pairs.map(pair => pair.right_id), expected)
  assert_eq(b.join_regions(a).pairs.map(pair => pair.left_id), expected)
  assert_eq(a.join_regions(a).pairs.length(), 1)
  assert_eq(a.intersecting_pairs().pairs.length(), 0)
  let touching = b.intersecting_pairs()
  assert_eq(touching.pairs.length(), 66)
  for i, pair in touching.pairs {
    assert_eq(pair.left_id, i)
    assert_eq(pair.right_id, i + 1)
    assert_eq(pair.kind, SharedEdge)
  }
  assert_eq(b.join_regions(b).pairs.length(), 67 + 2 * 66)
  assert_true(b.remove(10))
  assert_eq(b.intersecting_pairs().pairs.length(), 64)
  assert_eq(a.join_regions(b).pairs.length(), expected.length() - 1)
}

///|
test "invalid query limits fail without changing the index" {
  let index = spatial_layer()
  let p = tp(5.0, 5.0)
  for radius in [-1.0, 0.0 / 0.0, 1.0 / 0.0] {
    assert_true(
      try {
        ignore(index.within_radius(p, radius))
        false
      } catch {
        InvalidSpatialQuery(_) => true
      },
    )
    assert_true(
      try {
        ignore(index.query_corridor([p, p], radius))
        false
      } catch {
        InvalidSpatialQuery(_) => true
      },
    )
  }
  assert_true(
    try {
      ignore(index.nearest(p, 0))
      false
    } catch {
      InvalidSpatialQuery(_) => true
    },
  )
  assert_true(
    try {
      ignore(index.query_path([p]))
      false
    } catch {
      InvalidSpatialQuery(_) => true
    },
  )
  assert_true(
    try {
      ignore(index.trace_path([]))
      false
    } catch {
      InvalidSpatialQuery(_) => true
    },
  )
  assert_eq(index.revision(), 1)
  assert_eq(index.validate(), [])
}
