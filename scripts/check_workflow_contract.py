"""Check the real file CLI against a deterministic rectangle state model.

Uses only Python's standard library. Rectangles are an independent oracle for
point membership, not a claim to validate every possible polygon topology.
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import random
import subprocess


ROOT = Path(__file__).resolve().parents[1]
if not __debug__:
    raise SystemExit("Run without Python optimization; the workflow checks require assertions.")
Box = tuple[int, int, int, int]


def feature(identifier: int, box: Box) -> dict:
    left, bottom, right, top = box
    return {
        "type": "Feature",
        "id": identifier,
        "properties": None,
        "geometry": {
            "type": "Polygon",
            "coordinates": [[[left, bottom], [right, bottom], [right, top],
                             [left, top], [left, bottom]]],
        },
    }


def collection(features: list[dict]) -> dict:
    return {"type": "FeatureCollection", "features": features}


def contains(box: Box, point: list[float], include_boundary: bool) -> bool:
    left, bottom, right, top = box
    x, y = point
    if include_boundary:
        return left <= x <= right and bottom <= y <= top
    return left < x < right and bottom < y < top


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8", newline="\n")


def cli_case(directory: Path, name: str, request: dict | str, code: int,
             *, stdout: bool = False) -> dict:
    source = directory / f"{name}-request.json"
    if isinstance(request, str):
        source.write_text(request, encoding="utf-8", newline="\n")
    else:
        write_json(source, request)
    destination = directory / f"{name}-result.json"
    if not stdout:
        destination.unlink(missing_ok=True)  # A prior successful run is not evidence.
    command = ["node", str(ROOT / "scripts/query_geojson.mjs"), str(source)]
    if not stdout:
        command.append(str(destination))
    process = subprocess.run(command, cwd=ROOT, capture_output=True, text=True,
                             encoding="utf-8", timeout=120)
    (directory / f"{name}-stderr.log").write_text(process.stderr, encoding="utf-8")
    assert process.returncode == code, (name, process.returncode, process.stderr)
    assert process.stdout.strip() if stdout else destination.is_file(), (name, process.stderr)
    text = process.stdout if stdout else destination.read_text(encoding="utf-8")
    report = json.loads(text)
    if stdout:
        write_json(destination, report)
    return report


def error_result(result: dict, *, message: str = "") -> None:
    assert result["ok"] is False, result
    # Keep the original machine-oriented error, and require useful human detail.
    assert isinstance(result.get("error"), str) and result["error"], result
    assert isinstance(result.get("message"), str) and result["message"].strip(), result
    if message:
        assert message in result["message"], (message, result)


def state_machine(directory: Path, seed: int, steps: int) -> dict:
    rng = random.Random(seed)
    initial: dict[int, Box] = {0: (0, 0, 2, 2), 1: (10, 10, 12, 12)}
    live = dict(initial)
    revision = len(initial)
    operations: list[dict] = []
    expected: list[dict] = []

    def query(point: list[float], include_boundary: bool = True) -> None:
        operations.append({"op": "query", "point": point,
                           "include_boundary": include_boundary})
        hits = sorted(i for i, box in live.items() if contains(box, point, include_boundary))
        expected.append({"ok": True, "hits": hits, "revision": revision})

    def modify(op: str, identifier: int, box: Box | None = None) -> None:
        nonlocal revision
        operation = {"op": op, "id": identifier} if op == "remove" else {
            "op": op, "regions": collection([feature(identifier, box)])}
        operations.append(operation)
        if op == "insert" and identifier in live:
            expected.append({"ok": False, "revision": revision})
            return
        changed = op == "insert" or identifier in live
        if changed:
            if op == "remove":
                del live[identifier]
            else:
                assert box is not None
                live[identifier] = box
            revision += 1
        expected.append({"ok": True, "changed": changed, "revision": revision})

    def reject(operation: dict, message: str = "") -> None:
        operations.append(operation)
        expected.append({"ok": False, "revision": revision, "message_contains": message})

    # Directed checks make the important failure paths independent of the seed.
    query([1, 1])
    modify("insert", 0, (30, 30, 31, 31))
    invalid = feature(0, (0, 0, 2, 2))
    invalid["geometry"]["coordinates"] = [[[0, 0], [2, 2], [0, 2], [2, 0], [0, 0]]]
    reject({"op": "replace", "regions": collection([invalid])}, "invalid polygon topology")
    query([1, 1])
    modify("replace", 99, (0, 0, 2, 2))
    modify("remove", 99)
    query([0, 1], True)
    query([0, 1], False)
    reject({"op": "unknown"}, "unknown operation")
    reject({"op": "remove", "id": 0.5}, "expected integer")
    reject({"op": "query", "point": [190, 0]}, "point outside longitude/latitude bounds")
    reject({"op": "query", "point": [0, 0], "include_boundary": "yes"},
           "include_boundary must be boolean")

    for _ in range(steps):
        op = rng.choice(["query", "query", "insert", "replace", "remove"])
        if op == "query":
            if live and rng.randrange(2):
                box = rng.choice(list(live.values()))
                point = [rng.choice([box[0], (box[0] + box[2]) / 2, box[2]]),
                         rng.choice([box[1], (box[1] + box[3]) / 2, box[3]])]
            else:
                point = [rng.randrange(-24, 25), rng.randrange(-24, 25)]
            query(point, bool(rng.randrange(2)))
        else:
            identifier = rng.randrange(18)
            x, y = rng.randrange(-20, 21), rng.randrange(-20, 21)
            box = (x, y, x + rng.randrange(1, 5), y + rng.randrange(1, 5))
            modify(op, identifier, box)

    # Query every final rectangle's centre and boundary, plus an outside point.
    # This catches stale directory/index updates even if the random stream did
    # not happen to revisit the modified region immediately afterwards.
    for box in list(live.values()):
        query([(box[0] + box[2]) / 2, (box[1] + box[3]) / 2])
        query([box[0], (box[1] + box[3]) / 2], False)
    query([170, 80])
    request = {"regions": collection([feature(i, box) for i, box in initial.items()]),
               "operations": operations}
    report = cli_case(directory, "state-machine", request, 1)
    assert report["ok"] is True and report["invariant_errors"] == [], report
    assert report["revision"] == revision, report
    assert len(report["results"]) == len(expected)
    for index, (want, actual) in enumerate(zip(expected, report["results"], strict=True)):
        assert actual["revision"] == want["revision"], (index, want, actual)
        if not want["ok"]:
            error_result(actual, message=want.get("message_contains", ""))
        else:
            for key, value in want.items():
                assert actual[key] == value, (index, want, actual)
    return {"seed": seed, "random_steps": steps, "operations": len(operations),
            "queries": sum("hits" in x for x in expected),
            "rejected_operations": sum(not x["ok"] for x in expected),
            "final_revision": revision, "operation_counts": dict(Counter(x["op"] for x in operations))}


def multipolygon(directory: Path) -> None:
    f = feature(9, (0, 0, 1, 1))
    other = feature(9, (10, 0, 11, 1))
    f["geometry"] = {"type": "MultiPolygon", "coordinates": [
        f["geometry"]["coordinates"], other["geometry"]["coordinates"]]}
    request = {"regions": collection([f]), "operations": [
        {"op": "query", "point": [0, 0.5]},
        {"op": "query", "point": [10, 0.5]},
        {"op": "query", "point": [0, 0.5], "include_boundary": False},
        {"op": "query", "point": [10, 0.5], "include_boundary": False},
        {"op": "query", "point": [5, 0.5]},
        {"op": "query", "point": [0.5, 0.5]},
        {"op": "query", "point": [10.5, 0.5]},
    ]}
    report = cli_case(directory, "multipolygon", request, 0)
    assert report["ok"] is True and report["invariant_errors"] == []
    for i, result in enumerate(report["results"]):
        assert result["ok"] is True and result["revision"] == 1, result
        decision = result["decisions"][0]
        assert decision["id"] == 9
        if i == 4:
            assert result["hits"] == [] and decision["location"] == "Outside", result
            assert decision["component"] is None and decision["boundary"] is None, result
        else:
            assert decision["component"] == (i % 2 if i < 4 else i - 5), result
            assert result["hits"] == ([] if i in (2, 3) else [9]), result
            assert decision["location"] == ("OnBoundary" if i < 4 else "Inside"), result
            if i < 4:
                assert decision["boundary"] == {"ring": 0, "edge": 3}, result
            else:
                assert decision["boundary"] is None, result


def initial_errors(directory: Path) -> int:
    empty = {"regions": collection([]), "operations": []}
    duplicate = {"regions": collection([feature(7, (0, 0, 1, 1)),
                                        feature(7, (2, 0, 3, 1))]), "operations": []}
    raw_duplicate_keys = json.dumps(empty)[:-1] + ', "operations": []}'
    cases = [
        ("invalid-json", "{", True, ""),
        ("duplicate-json-keys", raw_duplicate_keys, False, ""),
        ("duplicate-initial-ids", duplicate, False, "duplicate feature id"),
        ("invalid-operation-list", {**empty, "operations": {}}, False,
         "operations must be an array"),
    ]
    for name, request, stdout, message in cases:
        report = cli_case(directory, name, request, 1, stdout=stdout)
        error_result(report, message=message)
        assert "results" not in report, report
    usage = subprocess.run(["node", str(ROOT / "scripts/query_geojson.mjs")],
                           cwd=ROOT, capture_output=True, text=True,
                           encoding="utf-8", timeout=30)
    assert usage.returncode == 2 and "Usage:" in usage.stderr, usage
    return len(cases)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=20261123)
    parser.add_argument("--steps", type=int, default=200)
    args = parser.parse_args()
    if args.steps < 1:
        parser.error("--steps must be positive")
    directory = ROOT / "work/validation/workflow-contract"
    directory.mkdir(parents=True, exist_ok=True)
    summary = state_machine(directory, args.seed, args.steps)
    multipolygon(directory)
    summary["multipolygon_queries"] = 7
    summary["initial_error_cases"] = initial_errors(directory)
    summary["cli_usage_exit"] = 2
    write_json(directory / "summary.json", summary)
    print("Workflow CLI contract verified: " + json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
