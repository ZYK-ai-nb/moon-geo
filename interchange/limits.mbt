///|
// A shared limit applies to a whole geometry tree. An embedded header must
// never reset it. Count closing positions, typed empties and all children.
const MAX_DEPTH : Int32 = 32

///|
const MAX_NODES : Int32 = 16384

///|
const MAX_POSITIONS : Int32 = 200000

///|
// The region constructor checks topology with pairwise edge tests. Keep its
// workload separate from linear-size point and path decoding.
const MAX_SURFACE_POSITIONS : Int32 = 8192

///|
const MAX_BINARY : Int32 = 4194304

///|
const MAX_TEXT : Int32 = 16777216

///|
priv struct Budget {
  mut nodes : Int32
  mut positions : Int32
  mut surface_positions : Int32
}

///|
fn budget() -> Budget {
  { nodes: 0, positions: 0, surface_positions: 0, }
}

///|
fn Budget::node(self : Budget, depth : Int32) -> Unit raise CodecError {
  if depth > MAX_DEPTH {
    raise InvalidGeometry("geometry nesting exceeds \{MAX_DEPTH}")
  }
  if self.nodes >= MAX_NODES {
    raise InvalidGeometry("too many geometries in a single value")
  }
  self.nodes += 1
}

///|
fn Budget::add(
  self : Budget,
  count : Int32,
  surface~ : Bool = false,
) -> Unit raise CodecError {
  if count < 0 || count > MAX_POSITIONS - self.positions {
    raise InvalidGeometry("geometry exceeds the coordinate budget")
  }
  if surface {
    if count > MAX_SURFACE_POSITIONS - self.surface_positions {
      raise InvalidGeometry("geometry exceeds the polygon coordinate budget")
    }
    self.surface_positions += count
  }
  self.positions += count
}

///|
fn Budget::ring_size(
  self : Budget,
  ring : Array[@geo.Point],
) -> Int32 raise CodecError {
  self.add(ring.length(), surface=true)
  self.add(1, surface=true)
  4 + 16 * (ring.length() + 1)
}

///|
// The node and position limits bound the size well below Int32.MAX.
// The checked length also allows a consumer to preflight a binary record.
fn Budget::measure(
  self : Budget,
  value : Geometry,
  depth : Int32,
) -> Int32 raise CodecError {
  self.node(depth)
  match value {
    Position(_) => {
      self.add(1)
      21
    }
    Empty(Point) => 21
    Empty(_) => 9
    Path(points) => {
      self.add(points.length())
      9 + 16 * points.length()
    }
    Surface(polygon) => {
      let mut bytes = 9 + self.ring_size(polygon.shell())
      for hole in polygon.holes() {
        bytes += self.ring_size(hole)
      }
      bytes
    }
    Group(_, children) => {
      let mut bytes = 9
      for child in children {
        bytes += self.measure(child, depth + 1)
      }
      bytes
    }
  }
}

///|
/// Returns the exact encoded byte count, independent of WKB byte order.
/// Both writers check this bound before allocating their output buffer.
pub fn Geometry::wkb_size(self : Geometry) -> Int32 raise CodecError {
  let bytes = budget().measure(self, 1)
  if bytes > MAX_BINARY {
    raise InvalidGeometry("binary geometry exceeds the size limit")
  }
  bytes
}
