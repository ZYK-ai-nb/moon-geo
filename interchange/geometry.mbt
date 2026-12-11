///|
#derive(Debug)
pub(all) suberror CodecError {
  InvalidGeometry(String)
}

///|
pub extend CodecError with @debug.Debug::{to_repr}

///|
#derive(Debug, Eq)
pub(all) enum GeometryKind {
  Point
  LineString
  Polygon
  MultiPoint
  MultiLineString
  MultiPolygon
  GeometryCollection
}

///|
pub extend GeometryKind with @debug.Debug::{to_repr}

///|
/// The tree is abstract so callers cannot mutate decoded coordinates or create
/// cycles. A typed empty differs from a collection containing empty children.
enum Geometry {
  Empty(GeometryKind)
  Position(@geo.Point)
  Path(Array[@geo.Point])
  Surface(@geo.Polygon)
  Group(GeometryKind, Array[Geometry])
}

///|
pub fn Geometry::kind(self : Geometry) -> GeometryKind {
  match self {
    Empty(kind) | Group(kind, _) => kind
    Position(_) => Point
    Path(_) => LineString
    Surface(_) => Polygon
  }
}

///|
/// True if there are no coordinates, even in nested collection members.
pub fn Geometry::is_empty(self : Geometry) -> Bool {
  match self {
    Empty(_) => true
    Group(_, members) => members.all(fn(g) { g.is_empty() })
    _ => false
  }
}

///|
/// Shallow snapshot of a collection's children, including any typed empties.
pub fn Geometry::members(self : Geometry) -> Array[Geometry] {
  match self {
    Group(_, children) => children.copy()
    _ => []
  }
}

///|
pub fn Geometry::as_point(self : Geometry) -> @geo.Point raise CodecError {
  guard self is Position(p) else {
    raise InvalidGeometry("expected a non-empty Point")
  }
  p
}

///|
pub fn Geometry::as_line(self : Geometry) -> Array[@geo.Point] raise CodecError {
  match self {
    Path(points) => points.copy()
    Empty(LineString) => []
    _ => raise InvalidGeometry("expected a LineString")
  }
}

///|
pub fn Geometry::as_polygon(self : Geometry) -> @geo.Polygon raise CodecError {
  guard self is Surface(p) else {
    raise InvalidGeometry("expected a non-empty Polygon")
  }
  p
}

///|
/// Only Polygon and MultiPolygon are valid region values. A mixed collection
/// must not silently lose a component or change its component numbering.
pub fn Geometry::as_region(
  self : Geometry,
) -> @geo.MultiPolygon raise CodecError {
  match self {
    Surface(p) => @geo.MultiPolygon::from_polygon(p)
    Group(MultiPolygon, members) => {
      let parts : Array[@geo.Polygon] = []
      for i, item in members {
        guard item is Surface(p) else {
          raise InvalidGeometry("empty polygon at component \{i}")
        }
        parts.push(p)
      }
      checked_multi(parts)
    }
    _ => raise InvalidGeometry("expected a non-empty Polygon or MultiPolygon")
  }
}

///|
/// Explicit typed empties preserve the type tag in both representations.
pub fn empty(kind : GeometryKind) -> Geometry {
  Empty(kind)
}

///|
pub fn from_point(p : @geo.Point) -> Geometry {
  Position(p)
}

///|
pub fn from_line(points : Array[@geo.Point]) -> Geometry raise CodecError {
  if points.length() == 1 {
    raise InvalidGeometry("LineString requires zero or at least two points")
  }
  if points.is_empty() {
    return Empty(LineString)
  }
  Path(points.copy())
}

///|
pub fn from_polygon(p : @geo.Polygon) -> Geometry {
  Surface(p)
}

///|
/// Preserve the MultiPolygon type, even when it contains only one polygon.
pub fn from_region(region : @geo.MultiPolygon) -> Geometry {
  let polygons = region.polygons()
  if polygons.is_empty() {
    return Empty(MultiPolygon)
  }
  Group(MultiPolygon, polygons.map(fn(p) { Surface(p) }))
}

///|
fn member_kind(kind : GeometryKind) -> GeometryKind? raise CodecError {
  match kind {
    MultiPoint => Some(Point)
    MultiLineString => Some(LineString)
    MultiPolygon => Some(Polygon)
    GeometryCollection => None
    _ => raise InvalidGeometry("this geometry type cannot contain members")
  }
}

///|
fn checked_multi(
  parts : Array[@geo.Polygon],
) -> @geo.MultiPolygon raise CodecError {
  @geo.MultiPolygon::new(parts) catch {
    _ =>
      raise InvalidGeometry("overlapping or touching MultiPolygon components")
  }
}

///|
fn checked_group(
  kind : GeometryKind,
  children : Array[Geometry],
) -> Geometry raise CodecError {
  let required = member_kind(kind)
  if children.is_empty() {
    return Empty(kind)
  }
  let polygons : Array[@geo.Polygon] = []
  for i, child in children {
    if required is Some(expected) && child.kind() != expected {
      raise InvalidGeometry("wrong member type at component \{i}")
    }
    if kind == MultiPolygon && child is Surface(p) {
      polygons.push(p)
    }
  }
  if polygons.length() > 1 {
    ignore(checked_multi(polygons))
  }
  Group(kind, children)
}

///|
/// Construct a homogeneous Multi* or heterogeneous GeometryCollection.
/// The returned value owns its child list. Nested geometries are immutable.
pub fn collection(
  kind : GeometryKind,
  members : Array[Geometry],
) -> Geometry raise CodecError {
  let geometry = checked_group(kind, members.copy())
  ignore(geometry.wkb_size())
  geometry
}

///|
fn coordinate(x : Double, y : Double) -> @geo.Point raise CodecError {
  @geo.Point::new(x, y) catch {
    _ =>
      raise InvalidGeometry(
        "expected finite XY within MoonGeo coordinate bounds",
      )
  }
}

///|
fn check_ring(ring : Array[@geo.Point]) -> Unit raise CodecError {
  if ring.length() < 4 {
    raise InvalidGeometry(
      "a polygon ring needs four positions including closure",
    )
  }
  if ring[0] != ring[ring.length() - 1] {
    raise InvalidGeometry("a polygon ring must be explicitly closed")
  }
}

///|
fn checked_polygon(
  shell : Array[@geo.Point],
  holes : Array[Array[@geo.Point]],
) -> Geometry raise CodecError {
  let result = @geo.Polygon::new(shell, holes~) catch {
    @geo.InvalidRing(reason) | @geo.InvalidPolygon(reason) =>
      raise InvalidGeometry("invalid polygon: " + reason)
    _ => raise InvalidGeometry("invalid polygon")
  }
  Surface(result)
}

///|
fn wkt_label(kind : GeometryKind) -> String {
  match kind {
    Point => "POINT"
    LineString => "LINESTRING"
    Polygon => "POLYGON"
    MultiPoint => "MULTIPOINT"
    MultiLineString => "MULTILINESTRING"
    MultiPolygon => "MULTIPOLYGON"
    GeometryCollection => "GEOMETRYCOLLECTION"
  }
}

///|
fn wkb_tag(kind : GeometryKind) -> Int32 {
  match kind {
    Point => 1
    LineString => 2
    Polygon => 3
    MultiPoint => 4
    MultiLineString => 5
    MultiPolygon => 6
    GeometryCollection => 7
  }
}

///|
fn by_tag(tag : Int32) -> GeometryKind raise CodecError {
  match tag {
    1 => Point
    2 => LineString
    3 => Polygon
    4 => MultiPoint
    5 => MultiLineString
    6 => MultiPolygon
    7 => GeometryCollection
    _ => raise InvalidGeometry("unsupported WKB type or dimensional flags")
  }
}

///|
fn by_label(label : String) -> GeometryKind raise CodecError {
  match label {
    "POINT" => Point
    "LINESTRING" => LineString
    "POLYGON" => Polygon
    "MULTIPOINT" => MultiPoint
    "MULTILINESTRING" => MultiLineString
    "MULTIPOLYGON" => MultiPolygon
    "GEOMETRYCOLLECTION" => GeometryCollection
    _ => raise InvalidGeometry("unsupported WKT type")
  }
}
