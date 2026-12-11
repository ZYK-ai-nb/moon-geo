///|
// Exactly one source is accepted. The caller cannot smuggle in a second
// identifier through an operation field, a fallback format, or a rounding
// conversion. The direct codec API remains usable for non-geographic data.
fn read_one_region(operation : Json) -> (Int32, @geo.MultiPolygon) raise {
  let regions = optional_field(operation, "regions")
  let encoded = optional_field(operation, "encoded")
  match (regions, encoded) {
    (Some(document), None) => {
      let features = @gj.parse_feature_collection(document.stringify())
      guard features.length() == 1 else {
        raise InvalidRequest("insert/replace requires exactly one feature")
      }
      features[0]
    }
    (None, Some(record)) => {
      only_fields(record, ["id", "wkt", "wkb"])
      let id = integer(field(record, "id"))
      let value = match
        (optional_field(record, "wkt"), optional_field(record, "wkb")) {
        (Some(String(text)), None) => @io.parse_lonlat_wkt(text)
        (None, Some(String(text))) => @io.parse_hex_wkb(text)
        _ =>
          raise InvalidRequest(
            "encoded needs exactly one WKT or hex WKB string",
          )
      }
      let shape = value.as_region()
      @gj.check_extent(shape)
      (id, shape)
    }
    (None, None) => raise InvalidRequest("missing field: regions")
    _ => raise InvalidRequest("specify only one of regions and encoded")
  }
}

///|
fn distinct_ids(value : Json) -> Array[Int32] raise RequestError {
  guard value is Array(items) else {
    raise InvalidRequest("expected an array of region IDs")
  }
  let ids = []
  let seen : Map[Int32, Bool] = Map([])
  for item in items {
    let id = integer(item)
    if seen.contains(id) {
      raise InvalidRequest("duplicate selected ID: \{id}")
    }
    ids.push(id)
    seen[id] = true
  }
  ids
}

///|
fn export_selection(
  index : @geo.RegionIndex,
  operation : Json,
) -> @geo.RegionSnapshot raise {
  match optional_field(operation, "ids") {
    None => index.snapshot()
    Some(input) => {
      let selected = []
      for id in distinct_ids(input) {
        guard index.get_region(id) is Some(shape) else {
          raise InvalidRequest("unknown selection: \{id}")
        }
        selected.push((id, shape))
      }
      @geo.RegionSnapshot::new(selected, revision=index.revision())
    }
  }
}

///|
fn export_regions(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "format", "ids"])
  let selection = export_selection(index, operation)
  guard field(operation, "format") is String(format) else {
    raise InvalidRequest("format must be geojson, wkt or wkb")
  }
  if format == "geojson" {
    return {
      "ok": Json(true),
      "revision": revision(index),
      "regions": @gj.feature_collection(selection),
    }
  }
  if format != "wkt" && format != "wkb" {
    raise InvalidRequest("format must be geojson, wkt or wkb")
  }
  let records : Array[Json] = []
  for (id, shape) in selection.entries() {
    let geometry = @io.from_region(shape)
    let record : Json = if format == "wkt" {
      { "id": Json(id), "wkt": Json(@io.to_wkt(geometry)) }
    } else {
      { "id": Json(id), "wkb": Json(@io.to_hex_wkb(geometry)) }
    }
    records.push(record)
  }
  {
    "ok": Json(true),
    "revision": revision(index),
    "records": Json::array(records),
  }
}

///|
fn assignment_policy(operation : Json) -> @join.Assignment raise {
  let choice = optional_field(operation, "assignment")
  let order = optional_field(operation, "priority")
  match (choice, order) {
    (None, None) | (Some(String("all")), None) => @join.AllMatches
    (Some(String("unique")), None) => @join.UniqueOnly
    (Some(String("priority")), Some(ids)) => @join.Priority(distinct_ids(ids))
    (Some(String("priority")), None) =>
      raise InvalidRequest("priority assignment requires a list of region IDs")
    (_, Some(_)) =>
      raise InvalidRequest("priority list requires priority assignment")
    _ => raise InvalidRequest("assignment must be all, unique or priority")
  }
}

///|
fn join_query(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, [
    "op", "points", "assignment", "priority", "weight_property", "include_boundary",
  ])
  let weight_property = match optional_field(operation, "weight_property") {
    None => None
    Some(String(key)) => Some(key)
    _ => raise InvalidRequest("weight_property must be a property name")
  }
  let result = @join.join_features(
    index,
    field(operation, "points").stringify(),
    weight_property?,
    assignment=assignment_policy(operation),
    include_boundary=include_edges(operation),
  )
  {
    "ok": Json(true),
    "revision": revision(index),
    "summary": result.report.summary(),
    "points": result.collection,
  }
}
