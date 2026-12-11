///|
/// Output of a left spatial join. The annotated collection preserves the
/// original features, including properties and foreign members.
pub struct JoinedFeatures {
  report : JoinReport
  collection : Json
}

///|
fn parse_collection(text : String) -> (Json, Array[Json]) raise JoinError {
  let document = @json.parse(
    text,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => raise InvalidPointCollection("invalid JSON or duplicate keys")
  }
  guard document is Object(obj) &&
    obj.get("type") == Some(Json("FeatureCollection")) &&
    obj.get("features") is Some(Array(features)) else {
    raise InvalidPointCollection("expected a GeoJSON point FeatureCollection")
  }
  if obj.contains("crs") {
    raise InvalidPointCollection("custom coordinate systems are unsupported")
  }
  (document, features)
}

///|
fn read_sample(
  value : Json,
  position : Int32,
  weight_property : String?,
) -> Sample raise JoinError {
  guard value is Object(feature) && feature.get("type") == Some(Json("Feature")) else {
    raise InvalidSample(position, "expected a Feature")
  }
  if feature.contains("moon_geo") {
    raise InvalidSample(
      position, "reserved feature member moon_geo already exists",
    )
  }
  guard feature.get("id") is Some(number) && @jsonint.decode(number) is Ok(id) else {
    raise InvalidSample(position, "point id must be an exact Int32")
  }
  guard feature.get("geometry") is Some(Object(geometry)) &&
    geometry.get("type") == Some(Json("Point")) else {
    raise InvalidSample(position, "expected a Point geometry")
  }
  if feature.contains("crs") || geometry.contains("crs") {
    raise InvalidSample(position, "custom coordinate systems are unsupported")
  }
  guard geometry.get("coordinates") is Some(Array([lon, lat])) &&
    lon is Number(x, ..) &&
    lat is Number(y, ..) &&
    @jsonint.valid_ordinate(lon, latitude=false) &&
    @jsonint.valid_ordinate(lat, latitude=true) else {
    raise InvalidSample(
      position, "expected a two-dimensional longitude/latitude point",
    )
  }
  let point = @geo.Point::new(x, y) catch {
    _ => raise InvalidSample(position, "invalid point")
  }
  let properties = feature.get("properties")
  match properties {
    Some(Object(_)) | Some(Null) => ()
    _ => raise InvalidSample(position, "properties must be an object or null")
  }
  let weight = match weight_property {
    None => 1.0
    Some(key) => {
      guard properties is Some(Object(attrs)) &&
        attrs.get(key) is Some(number) &&
        number is Number(value, ..) else {
        raise InvalidSample(
          position,
          "missing or non-numeric weight property: " + key,
        )
      }
      if value == 0.0 && !(@jsonint.decode(number) is Ok(0)) {
        raise InvalidSample(position, "weight underflows binary64")
      }
      value
    }
  }
  { id, point, weight, }
}

///|
pub fn Disposition::label(self : Disposition) -> String {
  match self {
    Unmatched => "unmatched"
    Assigned => "assigned"
    Multiple => "multiple"
    Resolved => "resolved"
    Ambiguous => "ambiguous"
  }
}

///|
fn Allocation::annotation(self : Allocation, revision : Int32) -> Json {
  {
    "revision": Json(revision),
    "status": Json(self.disposition.label()),
    "hits": Json(self.hits),
    "assigned": Json(self.assigned),
    "boundary_ids": Json(self.boundaries),
    "weight": Json(self.sample.weight),
  }
}

///|
/// Preserve one output feature per input point, even if it has zero or
/// multiple matches. Weight is a measurement, interpreted as binary64.
/// When omitted every point contributes one unit.
pub fn join_features(
  index : @geo.RegionIndex,
  text : String,
  weight_property? : String,
  assignment~ : Assignment = AllMatches,
  include_boundary~ : Bool = true,
  rule~ : @geo.FillRule = EvenOdd,
) -> JoinedFeatures raise JoinError {
  let (collection, features) = parse_collection(text)
  let samples = []
  for position, value in features {
    samples.push(read_sample(value, position, weight_property))
  }
  let report = allocate(index, samples, assignment~, include_boundary~, rule~)
  // The parsed document belongs exclusively to this invocation. Do not add
  // foreign members until every sample and aggregate has passed validation.
  for i, feature in features {
    if feature is Object(fields) {
      fields["moon_geo"] = report.rows[i].annotation(report.revision)
    }
  }
  { report, collection, }
}

///|
/// Keep counters as decimal strings when they can exceed the JS safe integer
/// range. Region and sample identifiers remain bounded signed Int32 numbers.
pub fn JoinReport::summary(self : JoinReport) -> Json {
  let totals = self.totals.map(fn(group) {
    (
      {
        "id": Json(group.id),
        "count": Json(group.count),
        "boundary_count": Json(group.boundary_count),
        "weight": Json(group.weight),
      } : Json)
  })
  {
    "revision": Json(self.revision),
    "samples": Json(self.rows.length()),
    "input_weight": Json(self.input_weight),
    "unassigned_weight": Json(self.unassigned_weight),
    "unmatched": Json(self.unmatched),
    "ambiguous": Json(self.ambiguous),
    "overlapping": Json(self.overlapping),
    "regions": Json(totals),
    "candidates": Json(self.candidates.to_string()),
    "nodes_visited": Json(self.nodes_visited.to_string()),
    "entries_tested": Json(self.entries_tested.to_string()),
  }
}
