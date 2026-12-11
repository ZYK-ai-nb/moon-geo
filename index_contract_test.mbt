///|
test "independent tree mixed flat and nested envelopes" {
  for capacity in [4, 5, 7, 31, 128] {
    let tree = @moon-geo.RTree::new(capacity~)
    let coords = [-1.0e100, -5.0, -1.0e-220, -0.0, 0.0, 1.0e-220, 2.0, 1.0e100]
    let ids = Array::makei(257, i => {
      if i == 0 {
        -2147483648
      } else if i == 256 {
        2147483647
      } else {
        i - 128
      }
    })
    let boxes = Array::makei(257, i => {
      let x1 = coords[i / 8 % 8]
      let x2 = coords[i % 8]
      let y1 = coords[i / 2 % 8]
      let y2 = coords[i / 16 % 8]
      @moon-geo.BBox::new(x1.min(x2), y1.min(y2), x1.max(x2), y1.max(y2))
    })
    let active = Array::make(257, false)
    for step in 0..<1028 {
      let i = step * 73 % 257
      let id = ids[i]
      if active[i] {
        assert_true(tree.remove(id))
        assert_false(tree.remove(id))
      } else {
        tree.insert(id, boxes[i])
      }
      active[i] = !active[i]
      let x = coords[step / 8 % 8]
      let y = coords[step % 8]
      let found = tree.query(@moon-geo.BBox::new(x, y, x, y))
      let expected = []
      for j, b in boxes {
        if active[j] &&
          x >= b.min_x() &&
          x <= b.max_x() &&
          y >= b.min_y() &&
          y <= b.max_y() {
          expected.push(ids[j])
        }
      }
      assert_eq(found.entries.map(e => e.id), expected)
      if step % 23 == 0 {
        assert_eq(tree.validate(), [])
      }
    }
    assert_eq(tree.validate(), [])
    assert_eq(tree.length(), 0)
  }
}

///|
test "multilevel copy after public arrays and rollback" {
  let a = @moon-geo.Point::new(0.0, 0.0)
  let b = @moon-geo.Point::new(10.0, 0.0)
  let c = @moon-geo.Point::new(10.0, 10.0)
  let d = @moon-geo.Point::new(0.0, 10.0)
  let center = @moon-geo.Point::new(4.0, 4.0)
  let q = @moon-geo.Point::new(1.0, 3.0)
  let edge = @moon-geo.Point::new(2.0, 3.0)
  let shell = [a, b, c, d]
  let hole = [
    @moon-geo.Point::new(2.0, 2.0),
    @moon-geo.Point::new(6.0, 2.0),
    @moon-geo.Point::new(6.0, 6.0),
    @moon-geo.Point::new(2.0, 6.0),
  ]
  let holes = [hole]
  let p = @moon-geo.Polygon::new(shell, holes~)
  let shapes = [p]
  let multi = @moon-geo.MultiPolygon::new(shapes)
  let index = @moon-geo.RegionIndex::new(capacity=5)
  let ids = Array::makei(137, i => i - 69)
  for id in ids {
    index.insert(id, multi)
  }
  shell.clear()
  hole.clear()
  holes.clear()
  shapes.clear()
  p.holes()[0].clear()
  p.shell().clear()
  multi.polygons().clear()
  let first = index.query_point(q)
  assert_eq(first.hits, ids)
  first.hits.clear()
  first.decisions.clear()
  let stats = index.stats()
  let changes : Array[@moon-geo.RegionChange] = []
  for id in ids {
    changes.push(@moon-geo.Remove(id))
  }
  changes.push(@moon-geo.Remove(0))
  let rejected = try {
    ignore(index.apply_batch(changes, expected_revision=137))
    false
  } catch {
    @moon-geo.ChangeRejected(137, _) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(index.stats(), stats)
  assert_eq(index.query_point(q).hits, ids)
  assert_eq(index.query_point(center).hits, [])
  assert_eq(index.query_point(edge).hits, ids)
  assert_eq(index.query_point(edge, include_boundary=false).hits, [])
  assert_eq(index.validate(), [])
  ignore(changes.pop())
  assert_eq(index.apply_batch(changes, expected_revision=137), 138)
  assert_eq(index.query_point(q).hits, [])
  assert_eq(index.length(), 0)
  assert_eq(index.validate(), [])
}
