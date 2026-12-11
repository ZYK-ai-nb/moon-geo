///|
priv struct TextReader {
  text : String
  lon_lat : Bool
  mut offset : Int32
  budget : Budget
}

///|
fn TextReader::problem(self : TextReader, message : String) -> CodecError {
  InvalidGeometry("WKT at offset \{self.offset}: " + message)
}

///|
// WKT keywords and punctuation are ASCII. Offsets count UTF-16 code units
// so even diagnostics for an unexpected non-ASCII character are unambiguous.
fn TextReader::peek(self : TextReader) -> Int32 {
  if self.offset == self.text.length() {
    return -1
  }
  self.text[self.offset].to_int()
}

///|
fn TextReader::spaces(self : TextReader) -> Unit {
  while self.offset < self.text.length() {
    match self.peek() {
      9 | 10 | 13 | 32 => self.offset += 1
      _ => break
    }
  }
}

///|
fn TextReader::take(self : TextReader, token : Char) -> Bool {
  self.spaces()
  if self.peek() == token.to_int() {
    self.offset += 1
    return true
  }
  false
}

///|
fn TextReader::expect(self : TextReader, token : Char) -> Unit raise CodecError {
  if !self.take(token) {
    raise self.problem("expected '\{token}'")
  }
}

///|
fn letter(code : Int32) -> Bool {
  (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
}

///|
fn digit(code : Int32) -> Bool {
  code >= 48 && code <= 57
}

///|
fn TextReader::keyword(self : TextReader) -> String raise CodecError {
  self.spaces()
  let begin = self.offset
  while letter(self.peek()) {
    self.offset += 1
    if self.offset - begin > 18 {
      raise self.problem("unknown keyword")
    }
  }
  if begin == self.offset {
    raise self.problem("expected a geometry type or EMPTY")
  }
  self.text[begin:self.offset].to_owned().to_upper()
}

///|
fn TextReader::empty_marker(self : TextReader) -> Bool raise CodecError {
  self.spaces()
  if !letter(self.peek()) {
    return false
  }
  if self.keyword() != "EMPTY" {
    raise self.problem("expected EMPTY or an XY coordinate body")
  }
  true
}

///|
fn TextReader::digits(self : TextReader) -> Bool {
  let begin = self.offset
  while digit(self.peek()) {
    self.offset += 1
  }
  self.offset != begin
}

///|
fn TextReader::sign(self : TextReader) -> Unit {
  let sign = self.peek()
  if sign == 43 || sign == 45 {
    self.offset += 1
  }
}

///|
// WKT uses an optional sign, decimal point and exponent. Tokenize the whole
// number first, so a missing exponent or an adjacent sign cannot be mistaken
// for the next ordinate. The core converter handles binary64 rounding.
fn TextReader::number(
  self : TextReader,
  latitude~ : Bool,
) -> Double raise CodecError {
  let begin = self.offset
  self.sign()
  let integer = self.digits()
  let fractional = if self.peek() == 46 {
    self.offset += 1
    self.digits()
  } else {
    false
  }
  if !integer && !fractional {
    raise self.problem("expected a decimal coordinate")
  }
  if self.peek() == 69 || self.peek() == 101 {
    self.offset += 1
    self.sign()
    if !self.digits() {
      raise self.problem("incomplete decimal exponent")
    }
  }
  if self.offset - begin > 256 {
    raise self.problem("coordinate token exceeds 256 characters")
  }
  let raw = self.text[begin:self.offset]
  let value = @string.parse_double(raw) catch {
    _ => raise self.problem("invalid decimal coordinate")
  }
  if !value.is_finite() {
    raise self.problem("coordinate must be finite")
  }
  // Avoid changing topology by snapping a tiny nonzero endpoint onto zero.
  if (self.lon_lat || value == 0.0) &&
    !@jsonint.valid_decimal_ordinate(value, raw, latitude~) {
    if value == 0.0 {
      raise self.problem("coordinate underflows binary64")
    }
    raise self.problem("position outside longitude/latitude bounds")
  }
  value
}

///|
fn TextReader::xy(
  self : TextReader,
  surface~ : Bool = false,
) -> @geo.Point raise CodecError {
  self.budget.add(1, surface~)
  self.spaces()
  let x = self.number(latitude=false)
  let boundary = self.offset
  self.spaces()
  if self.offset == boundary {
    raise self.problem("XY ordinates must be separated by whitespace")
  }
  let y = self.number(latitude=true)
  coordinate(x, y)
}

///|
fn TextReader::positions(
  self : TextReader,
  ring~ : Bool,
) -> Array[@geo.Point] raise CodecError {
  self.expect('(')
  let points = [self.xy(surface=ring)]
  while self.take(',') {
    points.push(self.xy(surface=ring))
  }
  self.expect(')')
  if ring {
    check_ring(points)
  } else if points.length() < 2 {
    raise self.problem("LineString requires at least two positions")
  }
  points
}

///|
fn TextReader::polygon(self : TextReader) -> Geometry raise CodecError {
  self.expect('(')
  let shell = self.positions(ring=true)
  let holes : Array[Array[@geo.Point]] = []
  while self.take(',') {
    holes.push(self.positions(ring=true))
  }
  self.expect(')')
  checked_polygon(shell, holes)
}

///|
// Many producers use the historical flat MultiPoint form. Accept that
// form or the nested one, without changing dialect within a single list.
fn TextReader::multi_points(
  self : TextReader,
  depth : Int32,
) -> Geometry raise CodecError {
  self.expect('(')
  self.spaces()
  let flat = self.peek() != 40 && !letter(self.peek())
  let items : Array[Geometry] = []
  while true {
    self.budget.node(depth + 1)
    if flat {
      items.push(Position(self.xy()))
    } else if self.empty_marker() {
      items.push(Empty(Point))
    } else {
      self.expect('(')
      items.push(Position(self.xy()))
      self.expect(')')
    }
    if !self.take(',') {
      break
    }
  }
  self.expect(')')
  checked_group(MultiPoint, items)
}

///|
fn TextReader::group(
  self : TextReader,
  kind : GeometryKind,
  depth : Int32,
) -> Geometry raise CodecError {
  self.expect('(')
  let required = member_kind(kind)
  let members : Array[Geometry] = []
  while true {
    let child_kind = match required {
      Some(child) => child
      None => by_label(self.keyword())
    }
    members.push(self.body(child_kind, depth + 1))
    if !self.take(',') {
      break
    }
  }
  self.expect(')')
  checked_group(kind, members)
}

///|
fn TextReader::body(
  self : TextReader,
  kind : GeometryKind,
  depth : Int32,
) -> Geometry raise CodecError {
  self.budget.node(depth)
  if self.empty_marker() {
    return Empty(kind)
  }
  match kind {
    Point => {
      self.expect('(')
      let point = self.xy()
      self.expect(')')
      Position(point)
    }
    LineString => Path(self.positions(ring=false))
    Polygon => self.polygon()
    MultiPoint => self.multi_points(depth)
    MultiLineString | MultiPolygon | GeometryCollection =>
      self.group(kind, depth)
  }
}

///|
/// Parse one complete two-dimensional WKT geometry. Coordinates have the
/// same planar meaning as Point::new. SRID, Z and M are rejected.
pub fn parse_wkt(text : String) -> Geometry raise CodecError {
  read_text(text, lon_lat=false)
}

///|
/// Parse XY WKT with longitude in [-180, 180] and latitude in [-90, 90].
/// Check the original decimal before rounding can hide an out-of-range
/// ordinate. This checks individual coordinates, not projection or extent.
pub fn parse_lonlat_wkt(text : String) -> Geometry raise CodecError {
  read_text(text, lon_lat=true)
}

///|
fn read_text(text : String, lon_lat~ : Bool) -> Geometry raise CodecError {
  if text.length() > MAX_TEXT {
    raise InvalidGeometry("WKT exceeds the input size limit")
  }
  let reader : TextReader = { text, lon_lat, offset: 0, budget: budget(), }
  let kind = by_label(reader.keyword())
  let geometry = reader.body(kind, 1)
  reader.spaces()
  if reader.offset != text.length() {
    raise reader.problem("unexpected text after geometry")
  }
  geometry
}

///|
fn write_xy(out : StringBuilder, p : @geo.Point) -> Unit {
  out.write_string(p.x().to_string())
  out.write_char(' ')
  out.write_string(p.y().to_string())
}

///|
fn write_points(
  out : StringBuilder,
  points : Array[@geo.Point],
  close~ : Bool,
) -> Unit {
  out.write_char('(')
  for i, p in points {
    if i > 0 {
      out.write_string(", ")
    }
    write_xy(out, p)
  }
  if close {
    out.write_string(", ")
    write_xy(out, points[0])
  }
  out.write_char(')')
}

///|
fn write_text(out : StringBuilder, value : Geometry, named~ : Bool) -> Unit {
  if named {
    out.write_string(wkt_label(value.kind()))
    out.write_char(' ')
  }
  match value {
    Empty(_) => out.write_string("EMPTY")
    Position(p) => {
      out.write_char('(')
      write_xy(out, p)
      out.write_char(')')
    }
    Path(points) => write_points(out, points, close=false)
    Surface(polygon) => {
      out.write_char('(')
      write_points(out, polygon.shell(), close=true)
      for hole in polygon.holes() {
        out.write_string(", ")
        write_points(out, hole, close=true)
      }
      out.write_char(')')
    }
    Group(kind, members) => {
      out.write_char('(')
      for i, child in members {
        if i > 0 {
          out.write_string(", ")
        }
        write_text(out, child, named=kind == GeometryCollection)
      }
      out.write_char(')')
    }
  }
}

///|
/// Emit canonical type names, explicit ring closure and nested MultiPoint.
/// Numeric spelling and insignificant whitespace may change on round trips.
pub fn to_wkt(geometry : Geometry) -> String raise CodecError {
  ignore(geometry.wkb_size())
  let out = StringBuilder()
  write_text(out, geometry, named=true)
  let text = out.to_string()
  if text.length() > MAX_TEXT {
    raise InvalidGeometry("WKT exceeds the output size limit")
  }
  text
}
