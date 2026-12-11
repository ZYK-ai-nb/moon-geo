///|
/// Check the subset used by the file workflow without rounding coordinates.
/// The planar API allows values and extents wider than longitude/latitude.
pub fn check_extent(region : @geo.MultiPolygon) -> Unit raise GeoJsonError {
  let parts = region.polygons()
  if parts.is_empty() {
    raise InvalidGeoJson("a region must have at least one component")
  }
  for polygon in parts {
    let bounds = polygon.bounds()
    if bounds.min_x() < -180.0 ||
      bounds.max_x() > 180.0 ||
      bounds.min_y() < -90.0 ||
      bounds.max_y() > 90.0 {
      raise InvalidGeoJson("position outside longitude/latitude bounds")
    }
    if bounds.max_x() - bounds.min_x() > 180.0 {
      raise InvalidGeoJson("rings spanning over 180 degrees are unsupported")
    }
  }
}

///|
// The lexicographic minimum of a valid simple ring is an extreme vertex.
// At this vertex the exact local turn distinguishes its two orientations,
// including narrow rings where a floating shoelace sum rounds to zero.
fn counterclockwise(vertices : Array[@geo.Point]) -> Bool {
  let mut first = 0
  for i in 1..<vertices.length() {
    let v = vertices[i]
    let best = vertices[first]
    if v.x() < best.x() || (v.x() == best.x() && v.y() < best.y()) {
      first = i
    }
  }
  let n = vertices.length()
  let prev = if first == 0 { n - 1 } else { first - 1 }
  @geo.orientation(vertices[prev], vertices[first], vertices[(first + 1) % n]) ==
  @geo.CCW
}

///|
fn position_json(p : @geo.Point) -> Json {
  Json([p.x(), p.y()])
}

///|
fn ring_json(
  vertices : Array[@geo.Point],
  shell~ : Bool,
  normalize~ : Bool,
) -> Json {
  let reverse = normalize && counterclockwise(vertices) != shell
  let positions = [position_json(vertices[0])]
  for i in 1..<vertices.length() {
    let j = if reverse { vertices.length() - i } else { i }
    positions.push(position_json(vertices[j]))
  }
  positions.push(position_json(vertices[0]))
  Json::array(positions)
}

///|
fn polygon_json(poly : @geo.Polygon, normalize~ : Bool) -> Json {
  let rings = [ring_json(poly.shell(), shell=true, normalize~)]
  for hole in poly.holes() {
    rings.push(ring_json(hole, shell=false, normalize~))
  }
  Json::array(rings)
}

///|
/// Serialize the geometry only. Polygon and one-part MultiPolygon have
/// identical internal representations; a single part is emitted as Polygon.
/// Default output follows RFC 7946 exterior/hole winding. Passing false
/// keeps the original edge indexes for lossless MoonGeo checkpoints.
pub fn geometry_json(
  region : @geo.MultiPolygon,
  normalize~ : Bool = true,
) -> Json raise GeoJsonError {
  check_extent(region)
  let parts = region.polygons()
  if parts.length() == 1 {
    return {
      "type": Json("Polygon"),
      "coordinates": polygon_json(parts[0], normalize~),
    }
  }
  let coordinates = parts.map(fn(part) { polygon_json(part, normalize~) })
  { "type": Json("MultiPolygon"), "coordinates": Json::array(coordinates) }
}

///|
/// Export ID-sorted regions. RegionIndex retains only IDs and geometry:
/// never synthesize application properties or copy untrusted bounding boxes.
pub fn feature_collection(
  snapshot : @geo.RegionSnapshot,
  normalize~ : Bool = true,
) -> Json raise GeoJsonError {
  let features : Array[Json] = []
  for (id, region) in snapshot.entries() {
    let geometry = geometry_json(region, normalize~) catch {
      InvalidGeoJson(message) =>
        raise InvalidGeoJson("region \{id}: " + message)
    }
    features.push({
      "type": Json("Feature"),
      "id": Json(id),
      "properties": Json::null(),
      "geometry": geometry,
    })
  }
  { "type": Json("FeatureCollection"), "features": Json::array(features) }
}

///|
/// Version 1 stores the exact logical revision and ring order. Spatial tree
/// layout, diagnostics, undo history and application attributes are excluded.
pub fn snapshot_json(snapshot : @geo.RegionSnapshot) -> Json raise GeoJsonError {
  {
    "type": Json("MoonGeoSnapshot"),
    "format_version": Json(1),
    "revision": Json(snapshot.revision()),
    "regions": feature_collection(snapshot, normalize=false),
  }
}

///|
fn snapshot_number(
  fields : Map[String, Json],
  key : String,
) -> Int32 raise GeoJsonError {
  guard @jsonint.decode(field(fields, key)) is Ok(value) && value >= 0 else {
    raise InvalidGeoJson("expected nonnegative Int32: " + key)
  }
  value
}

///|
/// Only read snapshots from a trusted source. This checks syntax, region
/// topology, identity and version representation, not authenticity.
pub fn read_snapshot(text : String) -> @geo.RegionSnapshot raise GeoJsonError {
  let document = @json.parse(
    text,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => raise InvalidGeoJson("invalid checkpoint JSON or duplicate keys")
  }
  let fields = object(document)
  require_type(fields, "MoonGeoSnapshot")
  for key, _ in fields {
    match key {
      "type" | "format_version" | "revision" | "regions" => ()
      _ => raise InvalidGeoJson("unexpected checkpoint field: " + key)
    }
  }
  if snapshot_number(fields, "format_version") != 1 {
    raise InvalidGeoJson("unsupported checkpoint format")
  }
  let revision = snapshot_number(fields, "revision")
  let entries = parse_document(field(fields, "regions"))
  @geo.RegionSnapshot::new(entries, revision~) catch {
    @geo.InvalidSnapshot(message) => raise InvalidGeoJson(message)
    _ => raise InvalidGeoJson("invalid checkpoint contents")
  }
}
