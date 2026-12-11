///|
fn expected_revision(index : @geo.RegionIndex, operation : Json) -> Int32 raise {
  let expected = integer(field(operation, "expected_revision"))
  if expected != index.revision() {
    raise @geo.RevisionConflict(expected, index.revision())
  }
  expected
}

///|
fn read_changes(operation : Json) -> Array[@geo.RegionChange] raise {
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
  changes
}

///|
fn checkpoint(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op"])
  {
    "ok": Json(true),
    "revision": revision(index),
    "snapshot": @gj.snapshot_json(index.snapshot()),
  }
}

///|
fn start_index(request : Json) -> @geo.RegionIndex raise {
  only_fields(request, ["regions", "snapshot", "operations"])
  let initial = optional_field(request, "regions")
  let saved = optional_field(request, "snapshot")
  match (initial, saved) {
    (Some(regions), None) => @gj.build_index(regions.stringify())
    (None, Some(document)) =>
      @gj.read_snapshot(document.stringify()).build_index()
    (None, None) => raise InvalidRequest("missing field: regions")
    _ => raise InvalidRequest("specify only one of regions and snapshot")
  }
}

///|
fn patch_summary(patch : @geo.RegionPatch) -> Json {
  {
    "inserted": Json(patch.inserted()),
    "removed": Json(patch.removed()),
    "replaced": Json(patch.replaced()),
  }
}

///|
fn optional_decision(decision : @geo.RegionDecision?) -> Json {
  match decision {
    None => Json::null()
    Some(value) => decision_json(value)
  }
}

///|
fn impact_json(report : @geo.ImpactReport) -> Json {
  let changes = report.changes.map(fn(item) {
    let transitions = item.transitions.map(fn(delta) {
      (
        {
          "id": Json(delta.id),
          "before": optional_decision(delta.before),
          "after": optional_decision(delta.after),
        } : Json)
    })
    (
      {
        "sample": Json(item.sample),
        "point": Json([item.point.x(), item.point.y()]),
        "before": Json(item.before),
        "after": Json(item.after),
        "added": Json(item.added),
        "removed": Json(item.removed),
        "transitions": Json::array(transitions),
      } : Json)
  })
  {
    "before_revision": Json(report.before_revision),
    "after_revision": Json(report.after_revision),
    "points_tested": Json(report.points_tested),
    "points_refined": Json(report.points_refined),
    "nodes_visited": Json(report.nodes_visited),
    "entries_tested": Json(report.entries_tested),
    "candidates": Json(report.candidates),
    "changes": Json::array(changes),
  }
}

///|
// The actual batch API increments its revision even if all changes cancel
// out. Preview executes it on a separate logical index so the predicted
// revision and any failed_change offset match a normal submission.
fn preview(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, [
    "op", "expected_revision", "changes", "points", "include_boundary",
  ])
  let expected = expected_revision(index, operation)
  let changes = read_changes(operation)
  let samples = coordinates(field(operation, "points"))
  let include_boundary = include_edges(operation)
  let before = index.snapshot()
  let scratch = before.build_index()
  let projected = scratch.apply_batch(changes, expected_revision=expected)
  let after = scratch.snapshot()
  let impact = before.impact(after, samples, include_boundary~)
  {
    "ok": Json(true),
    "revision": revision(index),
    "projected_revision": Json(projected),
    "diff": patch_summary(before.diff(after)),
    "impact": impact_json(impact),
  }
}

///|
fn compare_saved(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "snapshot", "points", "include_boundary"])
  let before = @gj.read_snapshot(field(operation, "snapshot").stringify())
  let after = index.snapshot()
  let samples = coordinates(field(operation, "points"))
  let impact = before.impact(
    after,
    samples,
    include_boundary=include_edges(operation),
  )
  {
    "ok": Json(true),
    "revision": revision(index),
    "diff": patch_summary(before.diff(after)),
    "impact": impact_json(impact),
  }
}

///|
// The caller explicitly chooses a restore (replace current contents) or
// a merge (take only non-conflicting changes relative to a common base).
// A checkpoint revision never replaces the live revision of an existing index.
fn restore_saved(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "snapshot", "expected_revision"])
  let expected = expected_revision(index, operation)
  let requested = @gj.read_snapshot(field(operation, "snapshot").stringify())
  let patch = index.snapshot().diff(requested)
  let version = index.restore(requested, expected_revision=expected)
  {
    "ok": Json(true),
    "revision": Json(version),
    "changed": Json(version != expected),
    "diff": patch_summary(patch),
  }
}

///|
fn merge_saved(index : @geo.RegionIndex, operation : Json) -> Json raise {
  only_fields(operation, ["op", "base", "incoming", "expected_revision"])
  let expected = expected_revision(index, operation)
  let base = @gj.read_snapshot(field(operation, "base").stringify())
  let incoming = @gj.read_snapshot(field(operation, "incoming").stringify())
  let current = index.snapshot()
  let patch = base.diff(incoming).rebase(current)
  let version = index.apply_patch(patch, expected_revision=expected)
  {
    "ok": Json(true),
    "revision": Json(version),
    "changed": Json(version != expected),
    "diff": patch_summary(patch),
  }
}
