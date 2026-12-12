"""Replay a deterministic editing history against an independent point oracle."""
from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
from fractions import Fraction
import json
import re
from pathlib import Path
from random import Random
import subprocess
import tempfile

from check_workflow_contract import ROOT, collection, error_result, write_json


@dataclass(frozen=True)
class Parcel:
    x: int
    y: int
    hole: bool
    island: bool

    def point(self, dx=1, dy=1):
        return [self.x + dx, self.y + dy]

    def geometry(self):
        def square(left, bottom, size):
            return [self.point(left + dx, bottom + dy)
                    for dx, dy in [(0, 0), (size, 0), (size, size), (0, size), (0, 0)]]

        rings = [square(0, 0, 6)]
        if self.hole:
            rings.append(square(2, 2, 2)[::-1])
        if self.island:
            return dict(type="MultiPolygon", coordinates=[rings, [square(9, 0, 2)]])
        return dict(type="Polygon", coordinates=rings)

    def decide(self, identifier, point):
        # A bounding-box hit may still lie in a hole or between components.
        # Use interval comparisons only, without a ray cast or spatial index.
        x, y = point[0] - self.x, point[1] - self.y
        if not (0 <= x <= (11 if self.island else 6) and 0 <= y <= 6):
            return None
        row = dict(id=identifier, component=None, boundary=None, location="Outside")
        if x <= 6:
            component, size = 0, 6
        elif self.island and x >= 9 and y <= 2:
            component, size, x = 1, 2, x - 9
        else:
            return row
        if self.hole and component == 0 and 2 <= x <= 4 and 2 <= y <= 4:
            if 2 < x < 4 and 2 < y < 4:
                return row
            ring, edges = 1, (x == 2, y == 4, x == 4, y == 2)
        else:
            ring, edges = 0, (y == 0, x == size, y == size, x == 0)
        row["component"] = component
        if any(edges):
            # A vertex can belong to two edges. The first in ring order wins.
            row.update(location="OnBoundary", boundary=dict(ring=ring, edge=edges.index(True)))
        else:
            row["location"] = "Inside"
        return row


def layer(parcels):
    return collection([dict(type="Feature", id=i, properties=None, geometry=p.geometry())
                       for i, p in sorted(parcels.items())])


def snapshot(parcels, revision):
    return dict(type="MoonGeoSnapshot", format_version=1, revision=revision, regions=layer(parcels))


def predict(parcels, point, include=True):
    decisions = [d for i, p in sorted(parcels.items()) if (d := p.decide(i, point))]
    hits = [d["id"] for d in decisions if d["location"] == "Inside" or
            (include and d["location"] == "OnBoundary")]
    return dict(hits=hits, candidates=len(decisions), decisions=decisions)


def edit(op, identifier, parcel=None):
    if op == "remove":
        return dict(op=op, id=identifier)
    return dict(op=op, regions=layer({identifier: parcel}))


def build(stage):
    # Use the production file adapter and compiled API. Only the launcher is
    # private to this run, so parallel CI jobs never share a CLI build tree.
    build_dir = stage / "build"
    subprocess.run(["moon", "build", "app", "--target", "js", "--release", "--deny-warn",
                    "--target-dir", str(build_dir)], cwd=ROOT, check=True, timeout=180)
    module = build_dir / "js/release/build/app/app.js"
    launcher = stage / "replay.mjs"
    adapter = ROOT / "scripts/geojson-file.mjs"
    launcher.write_text(f"import {{runFile}} from '{adapter.as_uri()}';\n"
                        f"import api from '{module.as_uri()}';\n" + """
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
runFile(() => input => {
  const raw = api.run(input);
  const {results} = JSON.parse(raw);
  // The envelope carries strings, so a host float conversion cannot change
  // the spelling of an ID before it reaches the persistent-session API.
  const [layer, ...ops] = JSON.parse(readFileSync('steps.json', 'utf8'));
  const execute = api.openLayer(layer);
  assert.equal(ops.length, results.length);
  for (let i = 0; i < ops.length; i++) {
    const report = JSON.parse(execute(ops[i]));
    assert.equal(report.ok, true, 'step ' + i);
    assert.deepEqual(report.invariant_errors, [], 'invariants at step ' + i);
    assert.equal(report.revision, results[i].revision, 'revision at step ' + i);
    assert.deepEqual(report.results, [results[i]], 'result at step ' + i);
  }
  return raw;
});
""", encoding="utf-8")
    return launcher


def verify(launcher, stage, initial, steps):
    operations, expected = zip(*steps, strict=True)
    # Preserve raw decimal spellings in the input sent to the library.
    def encode(obj):
        raw = json.dumps(obj, separators=(",", ":"))
        raw = re.sub(r'"decimal:([-+0-9.eE]+)"', r'\1', raw)
        assert "decimal:" not in raw
        return raw

    text = encode({**initial, "operations": operations})
    write_json(stage / "steps.json", [encode(next(iter(initial.values()))),
                                     *(encode([op]) for op in operations)])
    source, result = stage / "request.json", stage / "result.json"
    source.write_text(text, encoding="utf-8")
    run = subprocess.run(["node", str(launcher), str(source), str(result)], cwd=stage,
                         capture_output=True, text=True, timeout=120)
    # Each session deliberately contains rejected operations. The document
    # remains valid and every later operation must still have a result.
    assert run.returncode == 1 and result.exists(), (run.returncode, run.stderr[:300])
    report = json.loads(result.read_bytes())
    assert report["ok"] and report["invariant_errors"] == [], str(report)[:240]
    assert report["revision"] == expected[-1]["revision"]
    assert len(report["results"]) == len(expected)
    for index, (row, want) in enumerate(zip(report["results"], expected, strict=True)):
        try:
            assert row["ok"] is want["ok"] and type(row["revision"]) is int
            if not want["ok"]:
                error_result(row, message=want["reason"])
                assert row.get("failed_change") == want.get("failed_change")
            for key, value in want.items():
                if key == "preview":
                    impact = row["impact"]
                    assert impact["before_revision"] == row["revision"]
                    assert impact["after_revision"] == row["projected_revision"]
                    assert [(c["sample"], c["before"], c["after"]) for c in impact["changes"]] == [
                        (i, before, after) for i, (before, after) in enumerate(value)]
                elif key != "reason":
                    assert row[key] == value, (key, str(value)[:220], str(row[key])[:220])
        except (KeyError, AssertionError) as exc:
            raise AssertionError(f"{stage.name}, operation {index} ({operations[index]['op']}): {exc}") from exc
    return report["results"][-1]["snapshot"]


def replay(seed, sessions, stage):
    rng = Random(seed)
    launcher = build(stage)
    stats = Counter()

    def parcel():
        return Parcel(rng.randrange(-12, 12) * 3, rng.randrange(-8, 8) * 3,
                      bool(rng.randrange(2)), bool(rng.randrange(2)))

    ids = [-2147483648, 0, 1, 2147483647, *range(-24, 0), *range(2, 22)]
    live = {i: parcel() for i in ids}
    revision = len(live)
    previous = None
    for session in range(sessions):
        # Do not use the returned snapshot as the expected state. The Python
        # model survives restarts independently of all MoonBit output.
        initial = {"regions": layer(live)} if previous is None else {"snapshot": previous}
        original = live.copy()
        steps = []

        def add(op, **want):
            ok = "reason" not in want
            steps.append((op, dict(ok=ok, revision=revision, **want)))
            stats[op["op"]] += 1
            if not ok:
                stats["rejected"] += 1

        def probe(point, include=True):
            add(dict(op="query", point=point, include_boundary=include),
                **predict(live, point, include))

        def save():
            add(dict(op="checkpoint"), snapshot=snapshot(live, revision))

        def inspect_all():
            for shape in live.values():
                probe(shape.point())
                probe(shape.point(3, 3))
                probe(shape.point(0, 0), False)
                if shape.hole:
                    probe(shape.point(2, 3))
                    probe(shape.point(2, 3), False)
                if shape.island:
                    probe(shape.point(8, 1))
                    probe(shape.point(10, 1))

        save()
        inspect_all()
        for cycle in range(8):
            # Vary the number of live entries, forcing removals and reinserts
            # across overlapping extents. Test every removed and reused ID.
            moving = rng.sample(ids, rng.randrange(3, 11))
            for i in moving:
                before = live.pop(i)
                revision += 1
                add(edit("remove", i), changed=True)
                probe(before.point())
            add(edit("remove", moving[0]), changed=False)
            rng.shuffle(moving)
            for i in moving:
                live[i] = parcel()
                revision += 1
                add(edit("insert", i, live[i]), changed=True)
                probe(live[i].point())

            target = ids[cycle] if cycle < 4 else rng.choice(ids)
            old = live[target]
            new = Parcel(old.x + (18 if old.x <= 0 else -18), old.y, not old.hole, not old.island)
            # Bad and good spellings round to exactly the same live Int32.
            zeros = "0" * rng.randrange(20, 90)
            invalid = f"{target}.{zeros}1" if target else "-1e-430"
            valid = f"{target}00e-2" if target else "-0e+10"
            assert Fraction(invalid).denominator != 1 and Fraction(valid) == target
            assert float(invalid) == target
            add(edit("remove", "decimal:" + invalid), reason="expected integer")
            probe(old.point())
            add(dict(edit("replace", target, new), id=target), reason="unexpected field")
            probe(old.point())
            # Keep the old area if an otherwise valid request has an open ring.
            broken = edit("replace", target, Parcel(new.x, new.y, False, False))
            broken["regions"]["features"][0]["geometry"]["coordinates"][0].pop()
            add(broken, reason="explicitly closed")
            probe(old.point())

            # A valid first removal must never leak out of a failed group.
            remove = edit("remove", target)
            add(dict(op="batch", expected_revision=revision, changes=[
                remove, edit("insert", "decimal:" + invalid, new),
            ]), reason="fractional feature", failed_change=1)
            probe(old.point())
            # Stage enough valid removals to exercise tree condensation.
            group = rng.sample(ids, 24)
            staged = [edit("remove", i) for i in group + [group[0]]]
            add(dict(op="batch", expected_revision=revision, changes=staged),
                reason="missing feature id", failed_change=len(group))
            for i in group:
                probe(live[i].point())
            save()

            # The edit moves a region between two disjoint footprints.
            # Compare old and new membership independently of the preview.
            points = [old.point(), new.point()]
            proposed = dict(live)
            proposed[target] = new
            batch = dict(expected_revision=revision,
                         changes=[remove, edit("insert", "decimal:" + valid, new)])
            add(dict(op="preview", points=points, **batch), projected_revision=revision + 1,
                diff=dict(removed=[], inserted=[], replaced=[target]),
                preview=[(predict(live, p)["hits"], predict(proposed, p)["hits"]) for p in points])
            for point in points:
                probe(point)
            revision += 1
            live = proposed
            add(dict(op="batch", **batch), changed=True, applied=2)
            add(dict(op="batch", **batch), reason="revision conflict")
            for point in points:
                probe(point)

            # Replace one region and test a vertex with both boundary policies.
            i = rng.choice(ids)
            live[i] = parcel()
            revision += 1
            add(edit("replace", i, live[i]), changed=True)
            probe(live[i].point(6, 6))
            probe(live[i].point(6, 6), False)

        if previous is not None:
            add(dict(op="restore", expected_revision=revision - 1, snapshot=previous),
                reason="revision conflict")
            save()
            if session % 3 == 2:
                add_restore = dict(op="restore", expected_revision=revision, snapshot=previous)
                assert original != live
                live = original
                revision += 1
                add(add_restore, changed=True)
                add(dict(add_restore, expected_revision=revision), changed=False)
        inspect_all()
        save()
        run_dir = stage / f"session-{session:03d}"
        run_dir.mkdir()
        previous = verify(launcher, run_dir, initial, steps)
    rejected = stats.pop("rejected")
    return dict(seed=seed, sessions=sessions, reopened=sessions - 1, final_revision=revision,
                operations=sum(stats.values()), rejected=rejected, events=dict(sorted(stats.items())))


def main():
    if not __debug__:
        raise SystemExit("Run without Python optimization.")
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--seed", type=int, default=20261212)
    args.add_argument("--sessions", type=int, default=12)
    options = args.parse_args()
    if options.sessions < 1:
        args.error("--sessions must be positive")
    root = ROOT / "work/validation/stateful"
    root.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(dir=root, prefix="run-"))
    print("Stateful replay:", stage, flush=True)
    summary = replay(options.seed, options.sessions, stage)
    write_json(stage / "summary.json", summary)
    print("Stateful replay passed", json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
