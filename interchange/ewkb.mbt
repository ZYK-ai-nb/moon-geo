///|
// EWKB uses the third high bit to mark a uint32 SRID after the type word.
// Reject every other bit extension rather than dropping Z or M ordinates.
const SRID_FLAG : Int32 = 0x20000000

///|
/// The identifier is preserved as metadata. No projection is performed.
struct ReferencedGeometry {
  geometry : Geometry
  srid : Int32
}

///|
/// Bind an explicit nonnegative identifier to geometry in the caller's CRS.
pub fn referenced(
  geometry : Geometry,
  srid~ : Int32,
) -> ReferencedGeometry raise CodecError {
  if srid < 0 {
    raise InvalidGeometry("SRID cannot be negative")
  }
  { geometry, srid, }
}

///|
pub fn ReferencedGeometry::srid(self : ReferencedGeometry) -> Int32 {
  self.srid
}

///|
/// Require the expected coordinate system before extracting a plain geometry.
/// Callers should bind the expected ID to their dataset, not to the input.
pub fn ReferencedGeometry::geometry(
  self : ReferencedGeometry,
  expected_srid~ : Int32,
) -> Geometry raise CodecError {
  if self.srid != expected_srid {
    raise InvalidGeometry("expected SRID \{expected_srid}, got \{self.srid}")
  }
  self.geometry
}

///|
pub fn ReferencedGeometry::as_region(
  self : ReferencedGeometry,
  expected_srid~ : Int32,
) -> @geo.MultiPolygon raise CodecError {
  self.geometry(expected_srid~).as_region()
}

///|
fn BinaryReader::header(
  self : BinaryReader,
  big : Bool,
  depth : Int32,
) -> GeometryKind raise CodecError {
  let tag = self.integer(big)
  let explicit = (tag & SRID_FLAG) != 0
  if !self.extended {
    if explicit {
      raise self.problem("EWKB requires the explicit SRID-aware reader")
    }
    return by_tag(tag)
  }
  if !explicit {
    if depth == 1 {
      raise self.problem("expected a top-level EWKB SRID")
    }
    return by_tag(tag)
  }
  let kind = by_tag(tag - SRID_FLAG)
  let id = self.integer(big)
  match self.srid {
    None => self.srid = Some(id)
    Some(outer) =>
      if outer != id {
        raise self.problem("nested SRID \{id} conflicts with \{outer}")
      }
  }
  kind
}

///|
/// Parse XY EWKB with a mandatory root SRID. Children inherit it unless they
/// supply the very same value. Each child has its own byte order marker.
pub fn parse_ewkb(bytes : Bytes) -> ReferencedGeometry raise CodecError {
  let (geometry, reference) = read_binary(bytes, extended=true)
  guard reference is Some(srid) else {
    raise InvalidGeometry("missing EWKB spatial reference")
  }
  referenced(geometry, srid~)
}

///|
/// Encode only the root SRID, as in a PostGIS geometry collection.
pub fn to_ewkb(
  value : ReferencedGeometry,
  big_endian~ : Bool = false,
) -> Bytes raise CodecError {
  write_binary(value.geometry, big_endian~, srid=Some(value.srid))
}

///|
pub fn parse_hex_ewkb(text : String) -> ReferencedGeometry raise CodecError {
  parse_ewkb(hex_bytes(text))
}

///|
pub fn to_hex_ewkb(
  value : ReferencedGeometry,
  big_endian~ : Bool = false,
) -> String raise CodecError {
  hex_text(to_ewkb(value, big_endian~))
}

///|
fn parse_srid(code : StringView) -> Int32 raise CodecError {
  if code.length() == 0 {
    raise InvalidGeometry("missing SRID")
  }
  let mut n = 0L
  for i in 0..<code.length() {
    let c = code[i].to_int()
    if !digit(c) {
      raise InvalidGeometry("SRID must be unsigned decimal digits")
    }
    n = n * 10L + (c - 48).to_int64()
    if n > 2147483647L {
      raise InvalidGeometry("SRID exceeds the supported Int32 range")
    }
  }
  n.to_int()
}

///|
/// Parse SRID=<decimal ID>;<WKT>. Missing, fractional or multiple reference
/// identifiers are rejected rather than coerced to the default CRS.
pub fn parse_ewkt(text : String) -> ReferencedGeometry raise CodecError {
  if text.length() > MAX_TEXT {
    raise InvalidGeometry("EWKT exceeds the text size limit")
  }
  guard text.split_once(";") is Some((prefix, payload)) &&
    prefix.split_once("=") is Some((key, token)) &&
    key.length() == 4 &&
    key.to_upper() == "SRID" else {
    raise InvalidGeometry("expected SRID=...; before geometry")
  }
  let srid = parse_srid(token)
  referenced(parse_wkt(payload.to_owned()), srid~)
}

///|
pub fn to_ewkt(value : ReferencedGeometry) -> String raise CodecError {
  let prefix = "SRID=\{value.srid};"
  let payload = to_wkt(value.geometry)
  if payload.length() > MAX_TEXT - prefix.length() {
    raise InvalidGeometry("EWKT exceeds the text size limit")
  }
  prefix + payload
}
