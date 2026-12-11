"""Use GEOS on the original shapes to verify the MoonBit CLI after real edits."""
from collections import Counter, defaultdict
from itertools import combinations
import json
import math
from pathlib import Path
import random
import subprocess

import shapely
from shapely.geometry import LineString, MultiPolygon, Point, Polygon, box, mapping

ROOT = Path(__file__).resolve().parents[1]
SEED = 20261211


def collection(shapes):
    return {"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": None, "id": key, "geometry": mapping(shape)}
        for key, shape in shapes.items()]}


def layer():
    # Interleaved extents force nontrivial R-tree descent. Use concavities,
    # holes, shared edges, duplicate geometries, disconnected components.
    shapes = {i-13: box(i % 6 * 6, i // 6 * 6, i % 6 * 6 + 6, i // 6 * 6 + 4)
              for i in range(30)}
    shapes[-50] = Polygon([(1, 1), (17, 1), (17, 17), (1, 17)],
                          [[(3, 3), (3, 15), (15, 15), (15, 3)]])
    shapes[35] = Polygon([(7, 2), (14, 2), (14, 5), (10, 5), (10, 15), (7, 15)])
    shapes[36] = MultiPolygon([box(-3, -2, 0, 1), box(25, 19, 32, 25)])
    shapes[38] = shapes[-13]
    return shapes


def main():
    if not __debug__:
        raise SystemExit("Assertions required")
    rng = random.Random(SEED)
    regions = layer()
    operations, assertions = [], []
    body = {"regions": collection(regions), "operations": operations}
    revision = len(regions)

    def add(op, expected, kind=None):
        operations.append(op)
        assertions.append((revision, kind or op["op"], expected))

    def probe():
        return [rng.randrange(-10, 79) / 2, rng.randrange(-8, 64) / 2]

    def hits(g):
        return sorted(k for k, v in regions.items() if v.intersects(g))

    def pairs():
        keys = sorted(regions)
        return [(i, j) for i, j in combinations(keys, 2) if regions[i].intersects(regions[j])]

    for phase in range(3):
        if phase:
            moved = box(phase * 5, phase * 7, 11 + phase * 5, 13 + phase * 7)
            dropped = phase - 14
            changes = [{"op": "replace", "regions": collection({35: moved})},
                       {"op": "remove", "id": dropped}]
            # Fail only after the replacement and deletion have both run.
            add({"op": "batch", "expected_revision": revision, "changes": changes + [
                {"op": "remove", "id": dropped}]}, 2, "rejected")
            add({"op": "intersections"}, pairs())
            regions[35] = moved
            del regions[dropped]
            revision += 1
            add({"op": "batch", "expected_revision": revision - 1, "changes": changes}, 2)
        add({"op": "intersections"}, pairs())
        other = {35: box(-1, -1, 7, 7), -9: box(0, 16, 32, 21)}
        add({"op": "intersections", "other": collection(other)},
            sorted((i, j) for i, a in regions.items() for j, b in other.items() if a.intersects(b)))
        for pos in [[2, 2], [3, 3], [9, 9], [6, 0], [0, 0]] + [probe() for _ in range(19)]:
            q = Point(pos)
            ordered = sorted((g.distance(q), i) for i, g in regions.items())
            add({"op": "nearest", "point": pos, "k": 5}, ordered[:5])
            add({"op": "within_radius", "point": pos, "radius": 2.5},
                [(d, i) for d, i in ordered if d <= 2.5])
            a, b = pos
            rect = box(a, b, a + 1, b + 2)
            add({"op": "query_box", "bbox": list(rect.bounds)}, hits(rect))
            add({"op": "query_shape", "regions": collection({8: rect})}, hits(rect))
        for path in [[[-5, 0], [40, 0]], [[1, 1], [17, 17]], [[0, -2], [0, 15]]] + [
                [probe(), probe(), probe()] for _ in range(14)]:
            line = LineString(path)
            add({"op": "query_path", "points": path}, hits(line))
            add({"op": "query_segment", "points": path[:2]}, hits(LineString(path[:2])))
            add({"op": "corridor", "points": path, "radius": 1.25},
                {i: g.distance(line) for i, g in regions.items() if g.distance(line) <= 1.25})
            measure = {}
            for leg, (a, b) in enumerate(zip(path, path[1:])):
                segment = LineString([a, b])
                for i, g in regions.items():
                    if segment.intersects(g):
                        measure[i, leg] = g.intersection(segment).length / segment.length
            add({"op": "trace_path", "points": path}, measure)
    folder = ROOT / "work/validation/spatial"
    folder.mkdir(parents=True, exist_ok=True)
    source, target = folder / "input.json", folder / "actual.json"
    source.write_text(json.dumps(body), encoding="utf-8")
    target.unlink(missing_ok=True)
    process = subprocess.run(["node", str(ROOT / "scripts/query_geojson.mjs"), str(source), str(target)],
                             cwd=folder, capture_output=True, timeout=180)
    assert process.returncode == 1 and target.is_file(), process.stderr
    result = json.loads(target.read_bytes())
    assert result["ok"] and result["invariant_errors"] == [] and result["revision"] == revision
    counts = Counter()
    for n, (row, (version, kind, expected)) in enumerate(zip(result["results"], assertions, strict=True)):
        counts[kind] += 1
        assert row["revision"] == version and row["ok"] == (kind != "rejected"), (n, kind, row)
        if kind in ("nearest", "within_radius"):
            actual = [(h["distance"], h["id"]) for h in row["hits"]]
            assert [i for d, i in actual] == [i for d, i in expected], (n, actual, expected)
            assert all(math.isclose(d, e, abs_tol=1e-12) for (d, _), (e, _) in zip(actual, expected))
        elif kind == "intersections":
            assert [(p["left_id"], p["right_id"]) for p in row["pairs"]] == expected, (n, kind)
        elif kind == "corridor":
            observed = {h["id"]: h["distance"] for h in row["hits"]}
            assert len(observed) == len(row["hits"]) and observed.keys() == expected.keys(), (n, kind)
            assert all(math.isclose(d, expected[i], abs_tol=1e-12) for i, d in observed.items()), n
        elif kind == "trace_path":
            totals = defaultdict(float)
            for span in row["spans"]:
                lo, hi = span["start_fraction"], span["end_fraction"]
                assert 0 <= lo <= hi <= 1, (n, span)
                totals[span["id"], span["part"]] += hi - lo
            assert totals.keys() == expected.keys(), (n, totals.keys() ^ expected.keys())
            assert all(math.isclose(d, expected[key], abs_tol=2e-12) for key, d in totals.items()), n
        elif kind in ("batch", "rejected"):
            assert row["applied" if kind == "batch" else "failed_change"] == expected
        else:
            assert row["hits"] == expected, (n, expected, row)
    summary = dict(seed=SEED, operations=len(operations), checks=counts, revision=revision,
                   shapely=shapely.__version__, geos=shapely.geos_version_string)
    (folder / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
