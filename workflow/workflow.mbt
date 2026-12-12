///|
#derive(Debug)
suberror RequestError {
  InvalidRequest(String)
}

///|
pub extend RequestError with @debug.Debug::{to_repr}

///|
fn field(value : Json, name : String) -> Json raise RequestError {
  match value {
    Object(obj) =>
      match obj.get(name) {
        Some(v) => v
        None => raise InvalidRequest("missing field: " + name)
      }
    _ => raise InvalidRequest("expected object")
  }
}

///|
// The workflow envelope has a closed schema. Never ignore a second target ID,
// a misspelled boundary option, or a revision precondition on the wrong object.
// GeoJSON foreign members and application properties are handled separately.
fn only_fields(
  value : Json,
  allowed : Array[String],
) -> Unit raise RequestError {
  guard value is Object(fields) else { raise InvalidRequest("expected object") }
  for name, _ in fields {
    if !allowed.contains(name) {
      raise InvalidRequest("unexpected field: " + name)
    }
  }
}

///|
fn integer(value : Json) -> Int32 raise RequestError {
  match @jsonint.decode(value) {
    Ok(id) => id
    Err(Fractional) => raise InvalidRequest("expected integer")
    Err(NotInt32) => raise InvalidRequest("expected Int32")
  }
}

///|
fn coordinate(value : Json) -> @geo.Point raise {
  guard value is Array(v) && v.length() == 2 else {
    raise InvalidRequest("point requires two coordinates")
  }
  guard v[0] is Number(x, ..) && v[1] is Number(y, ..) else {
    raise InvalidRequest("point coordinates must be numbers")
  }
  guard @jsonint.valid_ordinate(v[0], latitude=false) &&
    @jsonint.valid_ordinate(v[1], latitude=true) else {
    raise InvalidRequest("point outside longitude/latitude bounds")
  }
  @geo.Point::new(x, y)
}

///|
fn revision(index : @geo.RegionIndex) -> Json {
  Json(index.revision())
}

///|
/// Return the same diagnostic used by workflow reports for a failed open.
/// For programmatic decisions, match the error variant.
pub fn error_message(error : Error) -> String {
  match error {
    InvalidRequest(message) => message
    @io.InvalidGeometry(message) => message
    @join.InvalidPriority(message) | @join.InvalidPointCollection(message) =>
      message
    @join.InvalidSample(position, message) => "sample \{position}: " + message
    @join.WeightOverflow => "weight total overflow"
    @geo.InvalidSpatialQuery(message) => message
    @geo.InvalidSnapshot(message) | @geo.EditFailure(message) => message
    @geo.MergeConflict(_) => "overlapping edits require conflict resolution"
    @geo.SourceMismatch(id) => "patch source differs at region \{id}"
    @geo.StaleRevision(expected, actual) =>
      "revision conflict: expected \{expected}, current \{actual}"
    @gj.InvalidGeoJson(message) => message
    @geo.InvalidRing(message) | @geo.InvalidPolygon(message) => message
    @geo.DuplicateId(id) => "duplicate feature id: \{id}"
    @geo.RevisionConflict(expected, actual) =>
      "revision conflict: expected \{expected}, current \{actual}"
    @geo.InvalidBatch(message) | @geo.ChangeRejected(_, message) => message
    @geo.InvalidCapacity => "invalid index capacity"
    @geo.RevisionExhausted => "revision exhausted"
    @geo.InvalidCoordinate => "invalid coordinates"
    _ => error.to_string()
  }
}

///|
fn query(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "point", "include_boundary"])
  let point = coordinate(field(operation, "point"))
  let report = index.query_point(
    point,
    include_boundary=include_edges(operation),
  )
  let decisions = report.decisions.map(decision_json)
  {
    "ok": Json(true),
    "revision": Json(report.revision),
    "hits": Json(report.hits),
    "candidates": Json(report.candidates),
    "entries_tested": Json(report.entries_tested),
    "nodes_visited": Json(report.nodes_visited),
    "decisions": Json(decisions),
  }
}

///|
fn parse_change(operation : Json) -> @geo.RegionChange raise {
  let op = field(operation, "op")
  if op == Json("remove") {
    only_fields(operation, ["op", "id"])
    return @geo.Remove(integer(field(operation, "id")))
  }
  if op == Json("insert") || op == Json("replace") {
    only_fields(operation, ["op", "regions", "encoded"])
    let (id, shape) = read_one_region(operation)
    return if op == Json("insert") {
      @geo.Insert(id, shape)
    } else {
      @geo.Replace(id, shape)
    }
  }
  raise InvalidRequest("unknown operation")
}

///|
fn batch(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "expected_revision", "changes"])
  let expected = expected_revision(index, operation)
  let changes = read_changes(operation)
  let version = index.apply_batch(changes, expected_revision=expected)
  {
    "ok": Json(true),
    "changed": Json(true),
    "applied": Json(changes.length()),
    "revision": Json(version),
  }
}

///|
fn apply(index : @geo.RegionIndex, operation : Json) -> Json raise {
  let op = field(operation, "op")
  match op {
    String("query") => return query(index, operation)
    String("batch") => return batch(index, operation)
    String("nearest") => return proximity_query(index, operation, nearest=true)
    String("within_radius") =>
      return proximity_query(index, operation, nearest=false)
    String("query_box")
    | String("query_shape")
    | String("query_segment")
    | String("query_path") => {
      guard op is String(name) else {
        raise InvalidRequest("unknown operation")
      }
      return overlap_query(index, operation, name)
    }
    String("trace_path") => return trace_query(index, operation)
    String("corridor") => return corridor_query(index, operation)
    String("intersections") => return layer_intersections(index, operation)
    String("join") => return join_query(index, operation)
    String("export") => return export_regions(index, operation)
    String("checkpoint") => return checkpoint(index, operation)
    String("preview") => return preview(index, operation)
    String("compare") => return compare_saved(index, operation)
    String("restore") => return restore_saved(index, operation)
    String("merge") => return merge_saved(index, operation)
    _ => ()
  }
  let changed = match parse_change(operation) {
    @geo.Remove(id) => {
      if index.revision() == 2147483647 && index.get_region(id) is Some(_) {
        raise InvalidRequest("revision exhausted")
      }
      index.remove(id)
    }
    @geo.Insert(id, shape) => {
      index.insert(id, shape)
      true
    }
    @geo.Replace(id, shape) => index.replace(id, shape)
  }
  { "ok": Json(true), "changed": Json(changed), "revision": revision(index) }
}

///|
// RC2 is making ParseError abstract. Use its public ToJson representation
// for diagnostics only. Unknown tags still fail closed as malformed JSON.
fn parse_message(error : @json.ParseError) -> String {
  match Json(error) {
    Array([String("DuplicateKey"), ..]) => "duplicate JSON object key"
    Array([String("DepthLimitExceeded"), ..]) | String("DepthLimitExceeded") =>
      "JSON nesting limit exceeded"
    _ => "invalid JSON"
  }
}

///|
fn parse_failure(error : @json.ParseError) -> String {
  let message = parse_message(error)
  let cause : Error = error
  (
    {
      "ok": Json(false),
      "error": Json(cause.to_string()),
      "message": Json(message),
    } : Json).stringify()
}

///|
fn process_operations(
  index : @geo.RegionIndex,
  operations : Array[Json],
) -> String {
  let results : Array[Json] = []
  for operation in operations {
    let result = apply(index, operation) catch {
      error => {
        let fields : Map[String, Json] = {
          "ok": Json(false),
          "error": Json(error.to_string()),
          "message": Json(error_message(error)),
          "revision": revision(index),
        }
        if error is @geo.ChangeRejected(position, _) {
          fields["failed_change"] = Json(position)
        }
        if error is @geo.MergeConflict(ids) {
          fields["conflicts"] = Json(ids)
        }
        if error is @join.InvalidSample(position, _) {
          fields["failed_sample"] = Json(position)
        }
        Json::object(fields)
      }
    }
    results.push(result)
  }
  (
    {
      "ok": Json(true),
      "results": Json(results),
      "revision": revision(index),
      "invariant_errors": Json(index.validate()),
    } : Json).stringify()
}

///|
fn request_failure(error : Error) -> String {
  (
    {
      "ok": Json(false),
      "error": Json(error.to_string()),
      "message": Json(error_message(error)),
    } : Json).stringify()
}

///|
/// A live region layer. Each session owns one index and revision history.
/// Use a batch for all-or-nothing edits; separate operations commit in order.
pub struct Session {
  priv index : @geo.RegionIndex
}

///|
/// Open an unmodified GeoJSON layer or a MoonGeoSnapshot. Never route the
/// original numbers through a host floating point parser before opening.
pub fn Session::open(source : String) -> Session raise {
  let doc = @json.parse(
    source,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    error => raise InvalidRequest(parse_message(error))
  }
  let index = match field(doc, "type") {
    String("MoonGeoSnapshot") => @gj.read_snapshot(source).build_index()
    String("FeatureCollection") => @gj.build_index(source)
    _ => raise InvalidRequest("expected a GeoJSON layer or MoonGeoSnapshot")
  }
  { index, }
}

///|
/// Apply a JSON array of operations to this session. Parse the entire input
/// before any writes. A malformed array leaves the current layer untouched.
pub fn Session::execute(self : Session, input : String) -> String {
  let doc = @json.parse(
    input,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    error => return parse_failure(error)
  }
  guard doc is Array(operations) else {
    return request_failure(InvalidRequest("expected an operation array"))
  }
  process_operations(self.index, operations)
}

///|
/// Processes a local request. Errors in an operation leave that operation unchanged
/// and are returned in order. Earlier successful operations remain committed.
pub fn run(input : String) -> String {
  try {
    let request = @json.parse(
      input,
      reject_duplicate_keys=true,
      preserve_number_repr=true,
    ) catch {
      error => return parse_failure(error)
    }
    let index = start_index(request)
    guard field(request, "operations") is Array(operations) else {
      raise InvalidRequest("operations must be an array")
    }
    process_operations(index, operations)
  } catch {
    error => request_failure(error)
  }
}
