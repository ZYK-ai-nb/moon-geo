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
  guard x >= -180.0 && x <= 180.0 && y >= -90.0 && y <= 90.0 else {
    raise InvalidRequest("point outside longitude/latitude bounds")
  }
  @geo.Point::new(x, y)
}

///|
fn revision(index : @geo.RegionIndex) -> Json {
  Json(index.revision())
}

///|
fn error_message(error : Error) -> String {
  match error {
    InvalidRequest(message) => message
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
  let boundary = match operation {
    Object(obj) =>
      match obj.get("include_boundary") {
        None => true
        Some(True) => true
        Some(False) => false
        _ => raise InvalidRequest("include_boundary must be boolean")
      }
    _ => raise InvalidRequest("expected operation object")
  }
  let report = index.query_point(point, include_boundary=boundary)
  let decisions = report.decisions.map(fn(d) {
    let location = match d.location {
      @geo.Inside => "Inside"
      @geo.Outside => "Outside"
      @geo.OnBoundary => "OnBoundary"
    }
    let witness = match d.boundary {
      None => Json::null()
      Some(w) => ({ "ring": Json(w.ring), "edge": Json(w.edge) } : Json)
    }
    let component = match d.component {
      Some(index) => Json(index)
      None => Json::null()
    }
    (
      {
        "id": Json(d.id),
        "location": Json(location),
        "component": component,
        "boundary": witness,
      } : Json)
  })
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
    only_fields(operation, ["op", "regions"])
    // The outer parser preserved every number's repr. stringify retains
    // these exact tokens for the standalone GeoJSON parser.
    let features = @gj.parse_feature_collection(
      field(operation, "regions").stringify(),
    )
    guard features.length() == 1 else {
      raise InvalidRequest("insert/replace requires exactly one feature")
    }
    let (id, shape) = features[0]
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
  let expected = integer(field(operation, "expected_revision"))
  if expected != index.revision() {
    raise @geo.RevisionConflict(expected, index.revision())
  }
  guard field(operation, "changes") is Array(raw) else {
    raise InvalidRequest("changes must be an array")
  }
  let changes : Array[@geo.RegionChange] = []
  for i, item in raw {
    let change = parse_change(item) catch {
      error => raise @geo.ChangeRejected(i, error_message(error))
    }
    changes.push(change)
  }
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
  if op == Json("query") {
    return query(index, operation)
  }
  if op == Json("batch") {
    return batch(index, operation)
  }
  let changed = match parse_change(operation) {
    @geo.Remove(id) => index.remove(id)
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
fn parse_failure(error : @json.ParseError) -> String {
  let message = match Json(error) {
    Array([String("DuplicateKey"), ..]) => "duplicate JSON object key"
    Array([String("DepthLimitExceeded"), ..]) | String("DepthLimitExceeded") =>
      "JSON nesting limit exceeded"
    _ => "invalid JSON"
  }
  let cause : Error = error
  (
    {
      "ok": Json(false),
      "error": Json(cause.to_string()),
      "message": Json(message),
    } : Json).stringify()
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
    only_fields(request, ["regions", "operations"])
    let index = @gj.build_index(field(request, "regions").stringify())
    guard field(request, "operations") is Array(operations) else {
      raise InvalidRequest("operations must be an array")
    }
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
  } catch {
    error =>
      (
        {
          "ok": Json(false),
          "error": Json(error.to_string()),
          "message": Json(error_message(error)),
        } : Json).stringify()
  }
}
