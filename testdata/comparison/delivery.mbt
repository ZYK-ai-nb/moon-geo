///|
/// One application-facing region represented by each package's public types.
/// All rings in this workload are axis-aligned, without a repeated last point.
struct DeliveryZone {
  id : Int32
  shape : @geo.MultiPolygon
  grid_item : @kit.SpatialItem
  kit_rings : Array[@kit.Polygon]
  bush_item : Item
  polygon : @mgholes.PolygonWithHoles
}

///|
fn zone(
  id : Int32,
  left : Double,
  bottom : Double,
  right : Double,
  top : Double,
  courtyard~ : Bool = false,
) -> DeliveryZone raise {
  let shell = [
    @geo.Point::new(left, bottom),
    @geo.Point::new(right, bottom),
    @geo.Point::new(right, top),
    @geo.Point::new(left, top),
  ]
  let holes = if courtyard {
    [
      [
        @geo.Point::new(2.0, 2.0),
        @geo.Point::new(2.0, 4.0),
        @geo.Point::new(3.0, 4.0),
        @geo.Point::new(3.0, 2.0),
      ],
    ]
  } else {
    []
  }
  let to_mg = fn(ring : Array[@geo.Point]) {
    ring.map(fn(p) { @mgcore.Point2D::new(p.x(), p.y()) })
  }
  {
    id,
    shape: @geo.MultiPolygon::from_polygon(@geo.Polygon::new(shell, holes~)),
    grid_item: @kit.SpatialItem::new(
      id,
      @kit.Bounds::new(left, bottom, right, top),
    ),
    kit_rings: [shell, ..holes].map(fn(ring) {
      @kit.Polygon::new(ring.map(fn(p) { @kit.Point::new(p.x(), p.y()) }))
    }),
    bush_item: Item::{ id, box: @rb.BBox::new(left, bottom, right, top), },
    polygon: @mgholes.polygon_with_holes_new(to_mg(shell), holes.map(to_mg)),
  }
}

///|
/// Apply the same explicit outer- and inner-boundary policy to both adapters.
fn kit_hit(zone : DeliveryZone, point : @kit.Point, closed : Bool) -> Bool {
  for i, polygon in zone.kit_rings {
    let ring = polygon.points
    for j, a in ring {
      let b = ring[(j + 1) % ring.length()]
      if @kit.point_on_segment(point, @kit.Segment::new(a, b)) {
        return closed
      }
    }
    if polygon.contains_point(point) != (i == 0) {
      return false
    }
  }
  true
}

///|
fn geometry_hit(
  zone : DeliveryZone,
  x : Double,
  y : Double,
  closed : Bool,
) -> Bool {
  let polygon = zone.polygon
  for ring in [polygon.outer, ..polygon.holes] {
    for i, a in ring {
      let b = ring[(i + 1) % ring.length()]
      if @mgri.robust_point_on_segment(x, y, a.x(), a.y(), b.x(), b.y()) {
        return closed
      }
    }
  }
  @mgholes.polygon_with_holes_contains(polygon, @mgcore.Point2D::new(x, y))
}

///|
/// The caller supplies the priority and aggregation for both adapted paths.
/// A first-match tie-break happens after filtering the bounding-box candidates.
fn delivery_stage(
  regions : @geo.RegionIndex,
  grid : @kit.GridSpatialIndex,
  bush : @rb.RBush[Item],
  zones : Map[Int32, DeliveryZone],
  samples : Array[@join.Sample],
  priority : Array[Int32],
  closed : Bool,
) -> Json raise {
  let report = @join.allocate(
    regions,
    samples,
    assignment=@join.Priority(priority),
    include_boundary=closed,
  )
  let hits : Array[Array[Int32]] = []
  let assigned : Array[Array[Int32]] = []
  let loads : Map[Int32, Double] = Map([])
  let mut unassigned = 0.0
  for sample in samples {
    let x = sample.point.x()
    let y = sample.point.y()
    let p = @kit.Point::new(x, y)
    let grid_ids = grid.query_point(p).items.map(fn(item) { item.id })
    let bush_ids = bush
      .search(@rb.BBox::new(x, y, x, y))
      .map(fn(item) { item.id })
    grid_ids.sort()
    bush_ids.sort()
    assert_eq(grid_ids, bush_ids)
    let kit = grid_ids.filter(fn(id) { kit_hit(zones[id], p, closed) })
    let mg = bush_ids.filter(fn(id) { geometry_hit(zones[id], x, y, closed) })
    assert_eq(kit, mg)
    hits.push(kit)
    let ranked = priority.filter(fn(id) { kit.contains(id) })
    if ranked.is_empty() {
      assigned.push([])
      unassigned += sample.weight
    } else {
      let chosen = ranked[0]
      assigned.push([chosen])
      loads[chosen] = loads.get(chosen).unwrap_or(0.0) + sample.weight
    }
  }
  assert_eq(report.rows.map(fn(row) { row.hits }), hits)
  assert_eq(report.rows.map(fn(row) { row.assigned }), assigned)
  assert_eq(report.unassigned_weight, unassigned)
  assert_eq(report.totals.length(), zones.length())
  for total in report.totals {
    assert_eq(total.weight, loads.get(total.id).unwrap_or(0.0))
  }
  {
    "revision": Json(report.revision),
    "include_boundary": Json(closed),
    "priority": Json(priority),
    "hits": Json(hits),
    "assigned": Json(assigned),
    "totals": Json(
      report.totals.map(fn(t) {
        ({ "id": Json(t.id), "weight": Json(t.weight) } : Json)
      }),
    ),
    "unassigned": Json(unassigned),
  }
}

///|
fn compare_delivery() -> Array[Json] raise {
  let regions = @geo.RegionIndex::new()
  let grid = @kit.GridSpatialIndex::new(
    @kit.Bounds::new(-1.0, -1.0, 10.0, 7.0),
    11,
    8,
  )
  let bush : @rb.RBush[Item] = @rb.RBush::new(fn(v) { v.box })
  let zones : Map[Int32, DeliveryZone] = Map([])
  // First four points are the orders from service-change.json. Zero-weight
  // probes check the hole edge, outer edge, split vertex and a distant point.
  let samples : Array[@join.Sample] = []
  for
    (x, y, weight) in [
      (1.0, 3.0, 4.0),
      (2.5, 3.0, 5.0),
      (4.0, 3.0, 3.0),
      (6.0, 3.0, 8.0),
      (2.0, 3.0, 0.0),
      (0.0, 3.0, 0.0),
      (4.0, 6.0, 0.0),
      (9.0, 3.0, 0.0),
    ] {
    samples.push(@join.Sample::{
      id: 101 + samples.length(),
      point: @geo.Point::new(x, y),
      weight,
    })
  }
  let stages : Array[(Array[Int32], Array[DeliveryZone], Array[Int32])] = [
    ([], [zone(7, 0.0, 0.0, 8.0, 6.0, courtyard=true)], [7]),
    (
      [7],
      [
        zone(11, 0.0, 0.0, 4.0, 6.0, courtyard=true),
        zone(12, 4.0, 0.0, 8.0, 6.0),
      ],
      [12, 11],
    ),
    ([], [zone(13, 3.5, 2.0, 7.0, 5.0)], [13, 12, 11]),
    ([13], [], [11, 12]),
  ]
  let results : Array[Json] = []
  for revision, stage in stages {
    let (remove, add, priority) = stage
    let changes : Array[@geo.RegionChange] = []
    for id in remove {
      changes.push(@geo.Remove(id))
      assert_true(grid.remove(id))
      assert_true(bush.remove(zones[id].bush_item))
      zones.remove(id)
    }
    for area in add {
      changes.push(@geo.Insert(area.id, area.shape))
      assert_true(grid.insert(area.grid_item))
      bush.insert(area.bush_item)
      zones[area.id] = area
    }
    assert_eq(
      regions.apply_batch(changes, expected_revision=revision),
      revision + 1,
    )
    for closed in [true, false] {
      results.push(
        delivery_stage(regions, grid, bush, zones, samples, priority, closed),
      )
    }
  }
  results
}
