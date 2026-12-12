"""Validate a simulated service pause against all 72 public atlas points."""
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path
import tempfile

from shapely.geometry import shape

from check_workflow_contract import ROOT, cli_case, error_result

DATA = ROOT / "atlas/data"
OUT = ROOT / "work/atlas-data"
PAUSED = [2, 9]  # Western Cape and Eastern Cape. Only simulated service changes.


def reference(regions, places):
    """Use GEOS directly on the source geometries, without a MoonGeo index."""
    polygons = {f["id"]: shape(f["geometry"]) for f in regions["features"]}
    assert len(polygons) == len(regions["features"]) == 9
    assert all(p.is_valid for p in polygons.values())
    assert len(places["features"]) == len({p["id"] for p in places["features"]}) == 72
    expected = []
    for feature in places["features"]:
        point = shape(feature["geometry"])
        assert point.geom_type == "Point" and point.is_valid
        hits = sorted(i for i, poly in polygons.items() if poly.covers(point))
        assert len(hits) <= 1, (feature["id"], hits)
        assert not any(polygons[i].touches(point) for i in hits), feature["id"]
        expected.append(hits)
    missing = [p["properties"]["name"] for p, hits in zip(places["features"], expected) if not hits]
    assert missing == ["Mossel Bay"], missing
    return expected


def check_join(row, places, expected, revision):
    assert row["ok"] and row["revision"] == revision
    totals = Counter(i for hits in expected for i in hits)
    unmatched = len(expected) - sum(totals.values())
    summary = row["summary"]
    assert summary["samples"] == summary["input_weight"] == len(expected)
    assert summary["revision"] == revision
    assert summary["unmatched"] == summary["unassigned_weight"] == unmatched
    assert summary["overlapping"] == summary["ambiguous"] == 0
    assert summary["regions"] == [
        dict(id=i, count=n, weight=n, boundary_count=0) for i, n in sorted(totals.items())
    ]
    assert row["points"]["type"] == "FeatureCollection"
    for source, result, hits in zip(places["features"], row["points"]["features"], expected, strict=True):
        assert {k: v for k, v in result.items() if k != "moon_geo"} == source, source["id"]
        assert result["moon_geo"] == dict(
            revision=revision, hits=hits, assigned=hits, weight=1, boundary_ids=[],
            status="assigned" if hits else "unmatched",
        ), (source["id"], result["moon_geo"], hits)
    return summary["unmatched"]


def verify(stage):
    regions, places = [json.loads((DATA / name).read_bytes()) for name in ("regions.json", "places.json")]
    names = {f["id"]: f["properties"] for f in regions["features"]}
    assert [names[i]["original"] for i in PAUSED] == ["Western Cape", "Eastern Cape"]
    baseline = reference(regions, places)
    # Removing a province from the active service set changes no other shape.
    paused = [[i for i in hits if i not in PAUSED] for hits in baseline]
    affected = [n for n, hits in enumerate(baseline) if hits != paused[n]]
    counts = Counter(i for n in affected for i in baseline[n])
    assert counts == {2: 12, 9: 14}, counts
    points = [feature["geometry"]["coordinates"] for feature in places["features"]]
    join = dict(op="join", points=places, assignment="unique")
    save = dict(op="checkpoint")
    edits = [dict(op="remove", id=i) for i in PAUSED]
    batch = dict(op="batch", expected_revision=9, changes=edits)
    preview = dict(batch, op="preview", points=points)
    bad = dict(batch, changes=[edits[0], dict(op="remove", id="BAD_ID")])
    # Inject the original number token after JSON encoding, before float conversion.
    body = json.dumps(dict(regions=regions, operations=[
        save, join, bad, join, preview, join, batch, join, save,
    ]))
    assert body.count('"BAD_ID"') == 1
    report = cli_case(stage, "pause", body.replace('"BAD_ID"', "9.0000000000000001"), 1)
    assert report["ok"] and not report["invariant_errors"] and report["revision"] == 10
    original, assigned, rejected, kept, plan, prior, applied, reduced, current = report["results"]
    assert original["ok"] and original["revision"] == 9
    assert check_join(assigned, places, baseline, 9) == 1
    error_result(rejected, message="expected integer")
    assert rejected["failed_change"] == 1 and rejected["revision"] == 9
    check_join(kept, places, baseline, 9)
    assert plan["ok"] and plan["revision"] == 9 and plan["projected_revision"] == 10
    assert plan["diff"] == dict(removed=PAUSED, inserted=[], replaced=[])
    impact = plan["impact"]
    assert impact["points_tested"] == 72
    assert [entry["sample"] for entry in impact["changes"]] == affected
    for entry in impact["changes"]:
        n = entry["sample"]
        assert entry["point"] == points[n]
        assert entry["before"] == entry["removed"] == baseline[n]
        assert entry["after"] == entry["added"] == paused[n]
    check_join(prior, places, baseline, 9)
    assert applied["ok"] and applied["applied"] == 2 and applied["revision"] == 10
    assert check_join(reduced, places, paused, 10) == 27
    assert current["ok"] and current["snapshot"]["revision"] == 10

    # Load the exported checkpoint in a new process and restore with a guard.
    restore = dict(op="restore", snapshot=original["snapshot"], expected_revision=10)
    report = cli_case(stage, "resume", dict(snapshot=current["snapshot"], operations=[
        dict(restore, expected_revision=9), join, restore, join, save,
    ]), 1)
    assert report["ok"] and not report["invariant_errors"] and report["revision"] == 11
    stale, still_paused, restored, reopened, final = report["results"]
    error_result(stale, message="revision conflict")
    assert stale["revision"] == 10
    check_join(still_paused, places, paused, 10)
    assert restored["ok"] and restored["changed"] and restored["revision"] == 11
    assert restored["diff"] == dict(inserted=PAUSED, removed=[], replaced=[])
    assert check_join(reopened, places, baseline, 11) == 1
    assert final["ok"] and final["snapshot"] == dict(original["snapshot"], revision=11)

    # Duplicate selected fields in properties for GIS tools that hide foreign members.
    exported = deepcopy(assigned["points"])
    for place in exported["features"]:
        annotation = place["moon_geo"]
        province = next(iter(annotation["assigned"]), None)
        props = names.get(province, {})
        extra = dict(province_id=province, province_name=props.get("name"),
                     province_code=props.get("code"), status=annotation["status"])
        assert not extra.keys() & place["properties"].keys()
        place["properties"].update(extra)
    output = stage / "assigned.geojson"
    output.write_text(json.dumps(exported, ensure_ascii=False, indent=2) + "\n",
                      encoding="utf-8", newline="\n")
    output.replace(OUT / output.name)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        verify(Path(tmp))
    print("Atlas verified against Shapely: 72 places, 71 unique, 1 unmatched (Mossel Bay).")
    print("Simulated pause: 12 Western Cape + 14 Eastern Cape, 45 assigned, 27 unmatched. "
          "Rejected fractional ID and stale restore. Restored 71/1.")
    print("Verified baseline assignments: work/atlas-data/assigned.geojson")


if __name__ == "__main__":
    main()
