///|
fn optional_field(value : Json, name : String) -> Json? raise RequestError {
  guard value is Object(fields) else { raise InvalidRequest("expected object") }
  fields.get(name)
}

///|
fn include_edges(value : Json) -> Bool raise RequestError {
  match optional_field(value, "include_boundary") {
    Some(True) | None => true
    Some(False) => false
    _ => raise InvalidRequest("include_boundary must be boolean")
  }
}

///|
fn location_text(value : @geo.Location) -> String {
  match value {
    @geo.Inside => "Inside"
    @geo.Outside => "Outside"
    @geo.OnBoundary => "OnBoundary"
  }
}

///|
fn witness_json(value : @geo.BoundaryWitness?) -> Json {
  match value {
    None => Json::null()
    Some(w) => { "ring": Json(w.ring), "edge": Json(w.edge) }
  }
}

///|
fn decision_json(d : @geo.RegionDecision) -> Json {
  let part = match d.component {
    None => Json::null()
    Some(i) => Json(i)
  }
  {
    "id": Json(d.id),
    "location": Json(location_text(d.location)),
    "component": part,
    "boundary": witness_json(d.boundary),
  }
}

///|
fn coordinates(values : Json) -> Array[@geo.Point] raise {
  guard values is Array(items) else {
    raise InvalidRequest("points must be an array")
  }
  let result = []
  for i, item in items {
    let point = coordinate(item) catch {
      InvalidRequest(message) => raise InvalidRequest("point \{i}: " + message)
      _ => raise InvalidRequest("point \{i}: invalid coordinates")
    }
    result.push(point)
  }
  result
}

///|
fn path_points(value : Json) -> Array[@geo.Point] raise {
  let points = coordinates(value)
  if points.length() < 2 {
    raise InvalidRequest("path requires at least two positions")
  }
  for i in 1..<points.length() {
    if (points[i].x() - points[i - 1].x()).abs() > 180.0 {
      raise InvalidRequest("path leg \{i - 1} crosses the antimeridian")
    }
  }
  points
}

///|
fn query_bounds(value : Json) -> @geo.BBox raise {
  guard value is Array([x0, y0, x1, y1]) else {
    raise InvalidRequest("bbox requires [west, south, east, north]")
  }
  let lo = coordinate(Json::array([x0, y0]))
  let hi = coordinate(Json::array([x1, y1]))
  if hi.x() - lo.x() > 180.0 {
    raise InvalidRequest("query box spans over 180 degrees")
  }
  @geo.BBox::new(lo.x(), lo.y(), hi.x(), hi.y()) catch {
    _ => raise InvalidRequest("reversed query box")
  }
}

///|
fn radius_value(value : Json) -> Double raise RequestError {
  guard value is Number(r, ..) && r.is_finite() && r >= 0.0 else {
    raise InvalidRequest("radius must be finite and nonnegative")
  }
  if r == 0.0 && !(@jsonint.decode(value) is Ok(0)) {
    raise InvalidRequest("radius underflows binary64")
  }
  r
}

///|
fn nearest_json(report : @geo.NearestReport) -> Json {
  let items = report.hits.map(fn(hit) {
    (
      {
        "id": Json(hit.id),
        "distance": Json(hit.distance),
        "location": Json(location_text(hit.location)),
        "component": Json(hit.component),
        "boundary": witness_json(hit.boundary),
      } : Json)
  })
  {
    "ok": Json(true),
    "revision": Json(report.revision),
    "hits": Json::array(items),
    "candidates": Json(report.candidates),
    "nodes_visited": Json(report.nodes_visited),
    "entries_tested": Json(report.entries_tested),
  }
}

///|
fn proximity_query(
  index : @geo.RegionIndex,
  operation : Json,
  nearest~ : Bool,
) -> Json raise {
  let point = coordinate(field(operation, "point"))
  if !nearest {
    only_fields(operation, ["op", "point", "radius"])
    let radius = radius_value(field(operation, "radius"))
    return nearest_json(index.within_radius(point, radius))
  }
  only_fields(operation, ["op", "point", "k", "max_distance"])
  let k = integer(field(operation, "k"))
  if k <= 0 {
    raise InvalidRequest("k must be a positive integer")
  }
  let report = match optional_field(operation, "max_distance") {
    None => index.nearest(point, k)
    Some(value) => index.nearest(point, k, max_distance=radius_value(value))
  }
  nearest_json(report)
}

///|
fn spatial_json(report : @geo.SpatialQueryReport) -> Json {
  let contacts = report.contacts.map(fn(hit) {
    (
      {
        "id": Json(hit.id),
        "component": Json(hit.component),
        "part": Json(hit.part),
        "kind": Json(hit.kind.label()),
        "boundary": witness_json(hit.boundary),
      } : Json)
  })
  {
    "ok": Json(true),
    "revision": Json(report.revision),
    "hits": Json(report.hits),
    "contacts": Json::array(contacts),
    "candidates": Json(report.candidates),
    "nodes_visited": Json(report.nodes_visited),
    "entries_tested": Json(report.entries_tested),
  }
}

///|
fn overlap_query(
  index : @geo.RegionIndex,
  operation : Json,
  op : String,
) -> Json raise {
  let report = match op {
    "query_box" => {
      only_fields(operation, ["op", "bbox"])
      index.query_box(query_bounds(field(operation, "bbox")))
    }
    "query_shape" => {
      only_fields(operation, ["op", "regions", "encoded"])
      let (_, shape) = read_one_region(operation)
      index.query_shape(shape)
    }
    "query_segment" => {
      only_fields(operation, ["op", "points"])
      let path = path_points(field(operation, "points"))
      if path.length() != 2 {
        raise InvalidRequest("segment requires exactly two positions")
      }
      index.query_segment(@geo.Segment::new(path[0], path[1]))
    }
    "query_path" => {
      only_fields(operation, ["op", "points"])
      index.query_path(path_points(field(operation, "points")))
    }
    _ => raise InvalidRequest("unknown spatial query")
  }
  spatial_json(report)
}

///|
fn trace_query(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "points"])
  let path = path_points(field(operation, "points"))
  let report = index.trace_path(path)
  let spans = report.spans.map(fn(span) {
    (
      {
        "id": Json(span.id),
        "component": Json(span.component),
        "part": Json(span.part),
        "start_fraction": Json(span.start_fraction),
        "end_fraction": Json(span.end_fraction),
        "location": Json(location_text(span.location)),
        "isolated": Json(span.isolated),
        "start_boundary": witness_json(span.start_boundary),
        "end_boundary": witness_json(span.end_boundary),
      } : Json)
  })
  {
    "ok": Json(true),
    "revision": Json(report.revision),
    "spans": Json::array(spans),
    "candidates": Json(report.candidates),
    "entries_tested": Json(report.entries_tested),
    "nodes_visited": Json(report.nodes_visited),
  }
}

///|
fn corridor_query(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "points", "radius"])
  let path = path_points(field(operation, "points"))
  let radius = radius_value(field(operation, "radius"))
  let report = index.query_corridor(path, radius)
  let hits = report.hits.map(fn(hit) {
    let kind = match hit.kind {
      Some(value) => Json(value.label())
      None => Json::null()
    }
    (
      {
        "id": Json(hit.id),
        "distance": Json(hit.distance),
        "part": Json(hit.part),
        "component": Json(hit.component),
        "kind": kind,
        "boundary": witness_json(hit.boundary),
      } : Json)
  })
  {
    "ok": Json(true),
    "revision": revision(index),
    "hits": Json::array(hits),
    "candidates": Json(report.candidates),
    "nodes_visited": Json(report.nodes_visited),
    "entries_tested": Json(report.entries_tested),
  }
}

///|
fn layer_intersections(
  index : @geo.RegionIndex,
  operation : Json,
) -> Json raise {
  only_fields(operation, ["op", "other"])
  let report = match optional_field(operation, "other") {
    None => index.intersecting_pairs()
    Some(doc) => index.join_regions(@gj.build_index(doc.stringify()))
  }
  let pairs = report.pairs.map(fn(pair) {
    (
      {
        "left_id": Json(pair.left_id),
        "right_id": Json(pair.right_id),
        "left_component": Json(pair.left_component),
        "right_component": Json(pair.right_component),
        "kind": Json(pair.kind.label()),
        "left_boundary": witness_json(pair.left_boundary),
      } : Json)
  })
  {
    "ok": Json(true),
    "revision": Json(report.left_revision),
    "right_revision": Json(report.right_revision),
    "pairs": Json::array(pairs),
    "candidates": Json(report.candidates),
    "node_pairs_visited": Json(report.node_pairs_visited),
    "entry_pairs_tested": Json(report.entry_pairs_tested),
  }
}
