///|
/// Imported by scripts/benchmark_regions.mjs in a disposable JS package.
/// No clocks, file I/O or host callbacks inside the measured query loops.
pub struct Scene {
  index : @geo.RegionIndex
  current : Array[@geo.Polygon]
  edits : Array[(Int32, @geo.Polygon, @geo.Polygon)]
  probes : Array[@geo.Point]
  stacked : Bool
}

///|
fn corner(id : Int32, stacked : Bool) -> (Double, Double) {
  if stacked {
    (0.0, 0.0)
  } else {
    ((id % 400).to_double() * 4.0, (id / 400).to_double() * 4.0)
  }
}

///|
fn box(x : Double, y : Double, width : Double) -> Array[@geo.Point] raise {
  [
    @geo.Point::new(x, y),
    @geo.Point::new(x + width, y),
    @geo.Point::new(x + width, y + width),
    @geo.Point::new(x, y + width),
  ]
}

///|
fn shape(id : Int32, stacked : Bool, shift : Double) -> @geo.Polygon raise {
  let (x, bottom) = corner(id, stacked)
  let y = bottom + shift
  let holes = if id % 8 == 0 { [box(x + 1.0, y + 1.0, 2.0)] } else { [] }
  @geo.Polygon::new(box(x, y, 4.0), holes~)
}

///|
#export_name("prepare")
pub fn prepare(n : Int32, stacked : Bool) -> Scene {
  try {
    let current = []
    for i in 0..<n {
      current.push(shape(i, stacked, 0.0))
    }
    let edits = []
    let probes = []
    // An interior probe at both the old and new location of each moved ID.
    for j in 0..<32 {
      let id = j * n / 32
      let (x, y) = corner(id, stacked)
      edits.push((id, current[id], shape(id, stacked, 10000.0)))
      probes.push(@geo.Point::new(x + 0.5, y + 0.5))
      probes.push(@geo.Point::new(x + 0.5, y + 10000.5))
    }
    // Mix hole centres, shared edges, hole rims and outside points.
    for j in 0..<16 {
      let id = (j * 7919 + 31) % n / 8 * 8
      let (x, y) = corner(id, stacked)
      probes.push(@geo.Point::new(x + 2.0, y + 2.0))
      probes.push(@geo.Point::new(x + 4.0, y + 2.0))
      probes.push(@geo.Point::new(x + 1.0, y + 2.0))
      probes.push(@geo.Point::new(x, -1.0))
    }
    {
      index: @geo.RegionIndex::new(capacity=8),
      current,
      edits,
      probes,
      stacked,
    }
  } catch {
    err => abort("invalid benchmark fixture: \{err}")
  }
}

///|
#export_name("build")
pub fn build(s : Scene) -> Unit {
  try {
    for id, polygon in s.current {
      s.index.insert_polygon(id, polygon)
    }
  } catch {
    _ => abort("region insert failed")
  }
}

///|
#export_name("move")
pub fn move_regions(s : Scene, shifted : Bool) -> Unit {
  try {
    for (id, before, after) in s.edits {
      let target = if shifted { after } else { before }
      if !s.index.replace(id, @geo.MultiPolygon::from_polygon(target)) {
        abort("lost ID \{id}")
      }
      s.current[id] = target
    }
  } catch {
    _ => abort("region replacement failed")
  }
}

///|
fn scan(s : Scene, p : @geo.Point) -> Array[Int32] {
  let ids = []
  for id, polygon in s.current {
    if polygon.bounds().contains(p) &&
      polygon.locate(p).location != @geo.Outside {
      ids.push(id)
    }
  }
  ids
}

///|
#export_name("indexed")
pub fn indexed(s : Scene) -> Int32 {
  let mut count = 0
  for p in s.probes {
    count += s.index.query_point(p).hits.length()
  }
  count
}

///|
#export_name("linear")
pub fn linear(s : Scene) -> Int32 {
  let mut count = 0
  for p in s.probes {
    count += scan(s, p).length()
  }
  count
}

///|
#export_name("verify")
pub fn verify(s : Scene, shifted : Bool, revision : Int32) -> String {
  if !s.index.validate().is_empty() || s.index.revision() != revision {
    abort("invalid index or revision")
  }
  let moved = Array::make(s.current.length(), false)
  for (id, _, _) in s.edits {
    moved[id] = shifted
  }
  let mut hits = 0
  let mut candidates = 0
  let mut tested = 0
  for q, p in s.probes {
    let report = s.index.query_point(p)
    let expected = []
    let mut boxes = 0
    // Independent oracle: closed rectangular shell minus an open hole.
    for id in 0..<s.current.length() {
      let (x, y) = corner(id, s.stacked)
      let dx = p.x() - x
      let dy = p.y() - y - (if moved[id] { 10000.0 } else { 0.0 })
      if dx >= 0.0 && dx <= 4.0 && dy >= 0.0 && dy <= 4.0 {
        boxes += 1
        if !(id % 8 == 0 && dx > 1.0 && dx < 3.0 && dy > 1.0 && dy < 3.0) {
          expected.push(id)
        }
      }
    }
    if report.hits != expected ||
      scan(s, p) != expected ||
      report.candidates != boxes ||
      report.revision != revision {
      abort("mismatch at probe \{q}, revision \{revision}")
    }
    hits += expected.length()
    candidates += report.candidates
    tested += report.entries_tested
  }
  let stats = s.index.stats()
  Json({
    "points": s.probes.length(),
    "hits": hits,
    "candidates": candidates,
    "entries_tested": tested,
    "height": stats.height,
    "revision": revision,
  }).stringify()
}
