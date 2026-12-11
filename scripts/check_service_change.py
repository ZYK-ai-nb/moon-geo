"""Run a two-session service-area migration against the real file interface."""
from copy import deepcopy
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
STAGE = ROOT / "work/validation/service-change"


def run(name: str, body: dict | str, exit_code: int = 0) -> dict:
    source = STAGE / f"{name}.json"
    target = STAGE / f"{name}-result.json"
    target.unlink(missing_ok=True)
    source.write_text(body if isinstance(body, str) else json.dumps(body), encoding="utf-8")
    command = ["node", str(ROOT / "scripts/query_geojson.mjs"), str(source), str(target)]
    proc = subprocess.run(command, cwd=STAGE, capture_output=True, timeout=120)
    assert proc.returncode == exit_code and target.is_file(), (name, proc.stderr)
    data = json.loads(target.read_bytes())
    if data["ok"]:
        assert data["invariant_errors"] == [], data
        assert all(row["ok"] for row in data["results"]) == (exit_code == 0), data
    else:
        assert exit_code == 1 and "results" not in data, data
    return data


def query(x: float, y: float = 3) -> dict:
    return {"op": "query", "point": [x, y]}


def main():
    if not __debug__:
        raise SystemExit("Assertions are required. Run without -O.")
    STAGE.mkdir(exist_ok=True, parents=True)
    source = (ROOT / "testdata/service-change.json").read_text(encoding="utf-8")
    scenario = json.loads(source)
    first = run("split", source)
    saved, preview, prior, commit, join, nearest, trace, pairs, export, after = first["results"]
    old = saved["snapshot"]
    new = after["snapshot"]
    assert old["revision"] == prior["revision"] == preview["revision"] == 1
    assert prior["hits"] == [7]
    assert commit["revision"] == preview["projected_revision"] == new["revision"] == 2
    assert preview["diff"] == {"inserted": [11, 12], "removed": [7], "replaced": []}
    changes = preview["impact"]["changes"]
    assert [(v["sample"], v["before"], v["after"]) for v in changes] == [
        (0, [7], [11]), (2, [7], [11, 12]), (3, [7], [12])]
    assert preview["impact"]["points_tested"] == 5
    assert [f["moon_geo"]["assigned"] for f in join["points"]["features"]] == [[11], [], [12], [12]]
    assert join["points"]["features"][0]["properties"]["order"] == 9007199254740993
    assert [r["weight"] for r in join["summary"]["regions"]] == [4, 11]
    assert join["summary"]["unassigned_weight"] == 5
    assert [(row["id"], row["distance"]) for row in nearest["hits"]] == [(11, .5), (12, 1.5)]
    assert nearest["hits"][0]["boundary"]["ring"] == 1
    assert [(s["id"], s["start_fraction"], s["end_fraction"]) for s in trace["spans"]] == [
        (11, .1, .3), (11, .4, .5), (12, .5, .9)]
    assert [(p["left_id"], p["right_id"]) for p in pairs["pairs"]] == [(11, 12)]
    # Re-open the exact checkpoint with another process. A stale restore must
    # not rewind the version or change either side of the shared boundary.
    second = run("resume", {"snapshot": new, "operations": [
        {"op": "compare", "snapshot": old, "points": scenario["operations"][1]["points"]},
        {"op": "restore", "expected_revision": 1, "snapshot": old}, query(4),
        {"op": "restore", "expected_revision": 2, "snapshot": old}, query(4),
        {"op": "checkpoint"},
    ]}, 1)
    diff, stale, kept, restored, current, final = second["results"]
    assert diff["impact"]["changes"] == changes
    assert not stale["ok"] and kept["hits"] == [11, 12] and kept["revision"] == 2
    assert restored["ok"] and current["hits"] == [7] and current["revision"] == 3
    assert final["snapshot"] == dict(old, revision=3)
    # Divergent edits of region 7 conflict. A disjoint addition survives a
    # later merge; reapplying the same incoming state is idempotent.
    moved = deepcopy(old)
    moved["revision"] = 2
    moved["regions"]["features"][0]["geometry"]["coordinates"] = [
        [[10, 0], [18, 0], [18, 6], [10, 6], [10, 0]]]
    added = deepcopy(moved["regions"]["features"][0])
    added["id"] = 20
    merge = {"op": "merge", "expected_revision": 2, "base": old, "incoming": new}
    branch = run("merge", {"snapshot": old, "operations": [
        {"op": "insert", "regions": {"type": "FeatureCollection", "features": [added]}},
        dict(merge, incoming=moved), query(1), dict(merge, expected_revision=3),
        query(1), query(15), {"op": "checkpoint"},
    ]}, 1)["results"]
    assert branch[1]["ok"] and branch[2]["hits"] == []
    assert branch[3]["conflicts"] == [7] and branch[4]["revision"] == 3
    assert branch[5]["hits"] == [7, 20]
    repeat = run("idempotent", {"snapshot": old, "operations": [
        {"op": "insert", "regions": {"type": "FeatureCollection", "features": [added]}},
        merge, dict(merge, expected_revision=3), query(15), query(4),
    ]})["results"]
    assert repeat[1]["revision"] == 3 and not repeat[2]["changed"]
    assert repeat[3]["hits"] == [20] and repeat[4]["hits"] == [11, 12]
    # Mutations in a rejected batch, including the first removal, cannot leak.
    records = export["records"]
    valid = {"op": "insert", "encoded": records[0]}
    bad = dict(valid, encoded=dict(records[0], wkb=records[0]["wkb"][:-2]))
    invalid = [
        bad, dict(valid, encoded=dict(records[0], wkb=records[0]["wkb"] + "00")),
        dict(valid, encoded=dict(records[0], wkt="POLYGON EMPTY")),
        dict(valid, encoded={"id": 11, "wkt": "POLYGON ((0 0,1 0,1 1,0 0)) tail"}),
        dict(valid, encoded={"id": 11, "wkt": "POLYGON ((0 0,181 0,1 1,0 0))"}),
        dict(valid, encoded=dict(records[0], id="fraction")),
        dict(valid, regions=old["regions"]),
    ]
    edits = [{"op": "batch", "expected_revision": 2, "changes": [{"op": "remove", "id": 11}, case]}
             for case in invalid]
    edits += [query(1), {"op": "batch", "expected_revision": 2,
                         "changes": [{"op": "remove", "id": 11}, valid]}, query(1)]
    body = json.dumps({"snapshot": new, "operations": edits}).replace('"fraction"', '11.0000000000000001')
    errors = run("wkb", body, 1)["results"]
    assert all(not r["ok"] and r["revision"] == 2 and r["failed_change"] == 1 for r in errors[:-3])
    assert errors[-3]["hits"] == errors[-1]["hits"] == [11] and errors[-1]["revision"] == 3
    # Syntactically valid but not safely representable IDs and revision guards.
    for i, (key, raw) in enumerate([
        ("revision", "2.0000000000000001"), ("revision", "-1"),
        ("revision", "2147483648"), ("format_version", "2"),
    ]):
        text = json.dumps({"snapshot": {**new, key: "sentinel"}, "operations": [query(1)]})
        assert run(f"checkpoint-{i}", text.replace('"sentinel"', raw), 1)["ok"] is False
    assert not run("two-sources", {"regions": old["regions"], "snapshot": new, "operations": []}, 1)["ok"]
    print("Service migration verified: preview, split, weighted join, exact properties, route, "
          "checkpoint reload, stale restore, conflict, idempotent merge and rejected encodings.")


if __name__ == "__main__":
    main()
