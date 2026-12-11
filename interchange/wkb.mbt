///|
priv struct BinaryReader {
  bytes : Bytes
  mut offset : Int32
  budget : Budget
  extended : Bool
  mut srid : Int32?
}

///|
fn BinaryReader::problem(self : BinaryReader, message : String) -> CodecError {
  InvalidGeometry("WKB at byte \{self.offset}: " + message)
}

///|
fn BinaryReader::remaining(self : BinaryReader) -> Int32 {
  self.bytes.length() - self.offset
}

///|
fn BinaryReader::order(self : BinaryReader) -> Bool raise CodecError {
  if self.remaining() < 1 {
    raise self.problem("missing byte order")
  }
  let tag = self.bytes[self.offset]
  self.offset += 1
  match tag.to_int() {
    0 => true
    1 => false
    _ => raise self.problem("byte order must be 0 or 1")
  }
}

///|
// Counts are uint32 in WKB. Reject an unrepresentable count before it
// becomes a negative Int32 or participates in any size multiplication.
fn BinaryReader::integer(
  self : BinaryReader,
  big : Bool,
) -> Int32 raise CodecError {
  if self.remaining() < 4 {
    raise self.problem("truncated uint32")
  }
  let at = self.offset
  self.offset += 4
  let mut n = 0U
  for i in 0..<4 {
    let index = if big { at + i } else { at + 3 - i }
    n = (n << 8) | self.bytes[index].to_uint()
  }
  if n > 2147483647U {
    raise self.problem("unsupported type flags or count outside Int32")
  }
  n.reinterpret_as_int()
}

///|
fn BinaryReader::count(
  self : BinaryReader,
  big : Bool,
  minimum_bytes~ : Int32,
  maximum~ : Int32,
) -> Int32 raise CodecError {
  let n = self.integer(big)
  if n > maximum {
    raise self.problem("count exceeds the remaining geometry budget")
  }
  if n > self.remaining() / minimum_bytes {
    raise self.problem("declared count exceeds the available payload")
  }
  n
}

///|
// Caller bounds-checks the complete pair before consuming either ordinate.
fn BinaryReader::ordinate(self : BinaryReader, big : Bool) -> Double {
  let at = self.offset
  self.offset += 8
  let mut bits = 0UL
  for i in 0..<8 {
    let index = if big { at + i } else { at + 7 - i }
    bits = (bits << 8) | self.bytes[index].to_uint64()
  }
  bits.reinterpret_as_double()
}

///|
// Only a Point record may use the conventional pair of NaNs for EMPTY.
// NaNs in a ring, a line, or just one ordinate are never placeholders.
fn BinaryReader::point(
  self : BinaryReader,
  big : Bool,
) -> Geometry raise CodecError {
  if self.remaining() < 16 {
    raise self.problem("truncated Point")
  }
  let x = self.ordinate(big)
  let y = self.ordinate(big)
  if x.is_nan() && y.is_nan() {
    return Empty(Point)
  }
  self.budget.add(1)
  Position(coordinate(x, y))
}

///|
fn BinaryReader::positions(
  self : BinaryReader,
  big : Bool,
  ring~ : Bool,
) -> Array[@geo.Point] raise CodecError {
  let n = self.count(
    big,
    minimum_bytes=16,
    maximum=MAX_POSITIONS - self.budget.positions,
  )
  if ring && n < 4 {
    raise self.problem("polygon ring has fewer than four positions")
  }
  if !ring && n == 1 {
    raise self.problem("LineString has only one position")
  }
  self.budget.add(n, surface=ring)
  let result : Array[@geo.Point] = []
  for _ in 0..<n {
    let x = self.ordinate(big)
    let y = self.ordinate(big)
    result.push(coordinate(x, y))
  }
  if ring {
    check_ring(result)
  }
  result
}

///|
fn BinaryReader::polygon(
  self : BinaryReader,
  big : Bool,
) -> Geometry raise CodecError {
  // Each ring needs a uint32 count and at least four coordinate pairs.
  let n = self.count(
    big,
    minimum_bytes=68,
    maximum=(MAX_SURFACE_POSITIONS - self.budget.surface_positions) / 4,
  )
  if n == 0 {
    return Empty(Polygon)
  }
  let outer = self.positions(big, ring=true)
  let holes : Array[Array[@geo.Point]] = []
  for _ in 1..<n {
    holes.push(self.positions(big, ring=true))
  }
  checked_polygon(outer, holes)
}

///|
fn BinaryReader::group(
  self : BinaryReader,
  kind : GeometryKind,
  big : Bool,
  depth : Int32,
) -> Geometry raise CodecError {
  let required = member_kind(kind)
  // Even the shortest empty child needs its own order, type and count.
  let n = self.count(
    big,
    minimum_bytes=if kind == MultiPoint { 21 } else { 9 },
    maximum=MAX_NODES - self.budget.nodes,
  )
  let items : Array[Geometry] = []
  for _ in 0..<n {
    items.push(self.geometry(depth + 1, required))
  }
  checked_group(kind, items)
}

///|
fn BinaryReader::geometry(
  self : BinaryReader,
  depth : Int32,
  required : GeometryKind?,
) -> Geometry raise CodecError {
  self.budget.node(depth)
  // Endianness belongs to this record only. A collection may legally mix
  // little- and big-endian children, so no mutable global order is kept.
  let big = self.order()
  let kind = self.header(big, depth)
  if required is Some(expected) && kind != expected {
    raise self.problem("wrong child type for homogeneous collection")
  }
  match kind {
    Point => self.point(big)
    LineString => {
      let positions = self.positions(big, ring=false)
      if positions.is_empty() {
        Empty(LineString)
      } else {
        Path(positions)
      }
    }
    Polygon => self.polygon(big)
    MultiPoint | MultiLineString | MultiPolygon | GeometryCollection =>
      self.group(kind, big, depth)
  }
}

///|
/// Parse one standard two-dimensional WKB record and require exact exhaustion.
/// ISO Z/M offsets, EWKB flags and embedded spatial reference IDs are rejected.
pub fn parse_wkb(bytes : Bytes) -> Geometry raise CodecError {
  read_binary(bytes, extended=false).0
}

///|
fn read_binary(
  bytes : Bytes,
  extended~ : Bool,
) -> (Geometry, Int32?) raise CodecError {
  if bytes.length() > MAX_BINARY {
    raise InvalidGeometry("WKB exceeds the input size limit")
  }
  let reader : BinaryReader = {
    bytes,
    offset: 0,
    budget: budget(),
    extended,
    srid: None,
  }
  let result = reader.geometry(1, None)
  if reader.remaining() != 0 {
    raise reader.problem("unused bytes after the geometry")
  }
  (result, reader.srid)
}

///|
priv struct BinaryWriter {
  out : @buffer.Buffer
  big : Bool
  mut srid : Int32?
}

///|
fn BinaryWriter::integer(self : BinaryWriter, value : Int32) -> Unit {
  if self.big {
    self.out.write_int_be(value)
  } else {
    self.out.write_int_le(value)
  }
}

///|
fn BinaryWriter::position(self : BinaryWriter, p : @geo.Point) -> Unit {
  if self.big {
    self.out.write_double_be(p.x())
    self.out.write_double_be(p.y())
  } else {
    self.out.write_double_le(p.x())
    self.out.write_double_le(p.y())
  }
}

///|
fn BinaryWriter::missing_point(self : BinaryWriter) -> Unit {
  // Emit a deterministic quiet NaN rather than depending on backend NaN
  // conversion. Both words use the byte order declared in this child.
  let quiet_nan = 0x7ff8000000000000UL
  if self.big {
    self.out.write_uint64_be(quiet_nan)
    self.out.write_uint64_be(quiet_nan)
  } else {
    self.out.write_uint64_le(quiet_nan)
    self.out.write_uint64_le(quiet_nan)
  }
}

///|
fn BinaryWriter::positions(
  self : BinaryWriter,
  points : Array[@geo.Point],
  ring~ : Bool,
) -> Unit {
  self.integer(if ring { points.length() + 1 } else { points.length() })
  for p in points {
    self.position(p)
  }
  if ring {
    self.position(points[0])
  }
}

///|
fn BinaryWriter::geometry(self : BinaryWriter, geometry : Geometry) -> Unit {
  self.out.write_byte(if self.big { 0 } else { 1 })
  let code = wkb_tag(geometry.kind())
  if self.srid is Some(srid) {
    self.integer(code | SRID_FLAG)
    self.integer(srid)
    self.srid = None
  } else {
    self.integer(code)
  }
  match geometry {
    Empty(Point) => self.missing_point()
    Empty(_) => self.integer(0)
    Position(p) => self.position(p)
    Path(points) => self.positions(points, ring=false)
    Surface(polygon) => {
      let holes = polygon.holes()
      self.integer(holes.length() + 1)
      self.positions(polygon.shell(), ring=true)
      for hole in holes {
        self.positions(hole, ring=true)
      }
    }
    Group(_, children) => {
      self.integer(children.length())
      for child in children {
        self.geometry(child)
      }
    }
  }
}

///|
/// Encode a standard WKB value. By default each header uses order 1 (NDR).
pub fn to_wkb(
  geometry : Geometry,
  big_endian~ : Bool = false,
) -> Bytes raise CodecError {
  write_binary(geometry, big_endian~, srid=None)
}

///|
fn write_binary(
  geometry : Geometry,
  big_endian~ : Bool,
  srid~ : Int32?,
) -> Bytes raise CodecError {
  let extra = if srid is Some(_) { 4 } else { 0 }
  let expected = geometry.wkb_size() + extra
  if expected > MAX_BINARY {
    raise InvalidGeometry("encoded geometry exceeds the binary limit")
  }
  let writer : BinaryWriter = {
    out: @buffer.Buffer(capacity=expected),
    big: big_endian,
    srid,
  }
  writer.geometry(geometry)
  if writer.out.length() != expected {
    raise InvalidGeometry("encoded WKB size does not match geometry")
  }
  writer.out.to_bytes()
}

///|
fn hex_digit(c : Int32) -> Int32 raise CodecError {
  match c {
    48..<=57 => c - 48
    65..<=70 => c - 55
    97..<=102 => c - 87
    _ => raise InvalidGeometry("WKB hex contains a non-hexadecimal character")
  }
}

///|
/// Parse unprefixed hexadecimal WKB. Ignore neither separators nor extra records.
pub fn parse_hex_wkb(text : String) -> Geometry raise CodecError {
  parse_wkb(hex_bytes(text))
}

///|
fn hex_bytes(text : String) -> Bytes raise CodecError {
  let n = text.length()
  if n > MAX_BINARY * 2 || n % 2 != 0 {
    raise InvalidGeometry("oversized or odd-length WKB hex")
  }
  let bytes = Bytes::makei(n / 2, i => {
    let hi = hex_digit(text[2 * i].to_int())
    let lo = hex_digit(text[2 * i + 1].to_int())
    (hi * 16 + lo).to_byte()
  })
  bytes
}

///|
/// Return uppercase WKB hex for file, SQL or JSON transport.
pub fn to_hex_wkb(
  geometry : Geometry,
  big_endian~ : Bool = false,
) -> String raise CodecError {
  hex_text(to_wkb(geometry, big_endian~))
}

///|
fn hex_text(bytes : Bytes) -> String {
  let digits = "0123456789ABCDEF".to_array()
  let out = StringBuilder(capacity=bytes.length() * 2)
  for byte in bytes {
    let value = byte.to_int()
    out.write_char(digits[value >> 4])
    out.write_char(digits[value & 15])
  }
  out.to_string()
}
