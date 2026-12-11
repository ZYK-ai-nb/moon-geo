///|
/// Headerless, two-column database export. The first column is a signed
/// decimal ID, the second is one geometry. Tabs and newlines are separators.
#derive(Debug, Eq)
pub(all) enum RowFormat {
  Wkt
  HexWkb
}

///|
#derive(Debug, Eq)
pub(all) enum ImportMode {
  InsertOnly
  ReplaceOnly
}

///|
/// Decode errors include the one-based input row. A conflict in a prepared
/// batch refers to the same row, regardless of its numeric region ID.
#derive(Debug)
pub(all) suberror RowError {
  InvalidTable(String)
  InvalidRow(Int32, String)
  StaleRevision(Int32, Int32)
  RejectedRow(Int32, Int32, String)
}

///|
/// A snapshot of individually valid records, preserving input order and the
/// original Polygon or MultiPolygon type. Geometry objects are immutable.
struct RegionRows {
  shapes : Array[(Int32, Geometry)]
  regions : Array[@geo.MultiPolygon]
  positions : Map[Int32, Int32]
}

///|
fn new_rows() -> RegionRows {
  { shapes: [], regions: [], positions: {}, }
}

///|
fn RegionRows::append(
  self : RegionRows,
  id : Int32,
  shape : Geometry,
) -> Unit raise RowError {
  let row = self.shapes.length() + 1
  if row > MAX_NODES {
    raise InvalidTable("too many rows in one import")
  }
  if self.positions.get(id) is Some(existing) {
    raise InvalidRow(
      row,
      "duplicate region \{id} first appears on row \{existing + 1}",
    )
  }
  let region = shape.as_region() catch {
    InvalidGeometry(reason) => raise InvalidRow(row, reason)
  }
  self.positions[id] = row - 1
  self.shapes.push((id, shape))
  self.regions.push(region)
}

///|
pub fn RegionRows::length(self : RegionRows) -> Int32 {
  self.shapes.length()
}

///|
/// Snapshot of the decoded, typed records for downstream inspection.
pub fn RegionRows::entries(self : RegionRows) -> Array[(Int32, Geometry)] {
  self.shapes.copy()
}

///|
/// Look up one decoded feature without changing its component order.
pub fn RegionRows::find(self : RegionRows, id : Int32) -> @geo.MultiPolygon? {
  match self.positions.get(id) {
    Some(i) => Some(self.regions[i])
    None => None
  }
}

///|
/// Validate already decoded records, for example WKB blobs from a database.
pub fn region_rows(
  records : Array[(Int32, Geometry)],
) -> RegionRows raise RowError {
  if records.is_empty() {
    raise InvalidTable("at least one region is required")
  }
  let table = new_rows()
  for (id, geometry) in records {
    table.append(id, geometry)
  }
  table
}

///|
// Never pass a database ID through Double. Require the entire field to be
// decimal so a parse that stops at a dot, comma or exponent cannot alias a key.
fn decimal_id(token : StringView, row : Int32) -> Int32 raise RowError {
  if token.length() == 0 {
    raise InvalidRow(row, "missing region ID")
  }
  let negative = token[0].to_int() == 45
  let begin = if negative { 1 } else { 0 }
  if begin == token.length() {
    raise InvalidRow(row, "expected digits after minus sign")
  }
  let mut magnitude = 0L
  let maximum = if negative { 2147483648L } else { 2147483647L }
  for i in begin..<token.length() {
    let code = token[i].to_int()
    if !digit(code) {
      raise InvalidRow(row, "expected a decimal Int32 ID")
    }
    magnitude = magnitude * 10L + (code - 48).to_int64()
    if magnitude > maximum {
      raise InvalidRow(row, "region ID outside Int32 range")
    }
  }
  if negative {
    (-magnitude).to_int()
  } else {
    magnitude.to_int()
  }
}

///|
fn parse_row(
  table : RegionRows,
  line : StringView,
  format : RowFormat,
) -> Unit raise RowError {
  let row = table.length() + 1
  guard line.split_once("\t") is Some((key, payload)) else {
    raise InvalidRow(row, "expected ID, tab and geometry")
  }
  let id = decimal_id(key, row)
  if payload.length() == 0 || payload.find("\t") is Some(_) {
    raise InvalidRow(row, "expected one geometry column")
  }
  let geometry = try {
    match format {
      Wkt => parse_wkt(payload.to_owned())
      HexWkb => parse_hex_wkb(payload.to_owned())
    }
  } catch {
    InvalidGeometry(reason) => raise InvalidRow(row, reason)
  }
  table.append(id, geometry)
}

///|
/// Parse all rows before touching an index. Accept LF, CRLF and an optional
/// final newline. Reject empty rows, lone CR and implicit delimiter changes.
pub fn parse_region_rows(
  text : String,
  format~ : RowFormat,
) -> RegionRows raise RowError {
  if text.length() > MAX_TEXT {
    raise InvalidTable("region table exceeds the text limit")
  }
  let table = new_rows()
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    let c = text[i].to_int()
    if c == 10 || c == 13 {
      parse_row(table, text[start:i], format)
      if c == 13 {
        if i + 1 == text.length() || text[i + 1].to_int() != 10 {
          raise InvalidRow(table.length(), "a CR must be followed by LF")
        }
        i += 1
      }
      start = i + 1
    }
    i += 1
  }
  if start < text.length() {
    parse_row(table, text[start:], format)
  }
  if table.length() == 0 {
    raise InvalidTable("at least one region is required")
  }
  table
}

///|
/// Write the headerless two-column representation with one LF per row.
/// Numeric keys use unpadded signed decimal spelling. Hex WKB is NDR.
pub fn RegionRows::encode(
  self : RegionRows,
  format~ : RowFormat,
) -> String raise RowError {
  let out = StringBuilder()
  let mut remaining = MAX_TEXT
  for i, entry in self.shapes {
    let (id, geometry) = entry
    let payload = try {
      match format {
        Wkt => to_wkt(geometry)
        HexWkb => to_hex_wkb(geometry)
      }
    } catch {
      InvalidGeometry(reason) => raise InvalidRow(i + 1, reason)
    }
    let key = id.to_string()
    let bytes = key.length() + payload.length() + 2
    if bytes > remaining {
      raise InvalidTable("encoded region table exceeds the text limit")
    }
    remaining -= bytes
    out.write_string(key)
    out.write_char('\t')
    out.write_string(payload)
    out.write_char('\n')
  }
  out.to_string()
}

///|
/// Produce a typed change list that can be combined with caller-supplied
/// deletions before one application-level commit.
pub fn RegionRows::changes(
  self : RegionRows,
  mode~ : ImportMode,
) -> Array[@geo.RegionChange] {
  let result : Array[@geo.RegionChange] = []
  for i, item in self.shapes {
    let id = item.0
    let region = self.regions[i]
    match mode {
      InsertOnly => result.push(@geo.Insert(id, region))
      ReplaceOnly => result.push(@geo.Replace(id, region))
    }
  }
  result
}

///|
/// Apply the entire table or none of it. Reject absent replacement targets
/// and duplicate insertions. A successful import advances exactly one revision.
pub fn RegionRows::apply(
  self : RegionRows,
  index : @geo.RegionIndex,
  mode~ : ImportMode,
  expected_revision~ : Int32,
) -> Int32 raise RowError {
  let changes = self.changes(mode~)
  index.apply_batch(changes, expected_revision~) catch {
    @geo.RevisionConflict(expected, actual) =>
      raise StaleRevision(expected, actual)
    @geo.InvalidBatch(reason) => raise InvalidTable(reason)
    @geo.ChangeRejected(i, reason) =>
      raise RejectedRow(i + 1, self.shapes[i].0, reason)
  }
}

///|
/// Build a fresh index from one transaction. Its first committed revision is 1.
pub fn RegionRows::build_index(
  self : RegionRows,
  capacity~ : Int32 = 8,
) -> @geo.RegionIndex raise RowError {
  let index = @geo.RegionIndex::new(capacity~) catch {
    _ => raise InvalidTable("invalid R-tree capacity")
  }
  ignore(self.apply(index, mode=InsertOnly, expected_revision=0))
  index
}
