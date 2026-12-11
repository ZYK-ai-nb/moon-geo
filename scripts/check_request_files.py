"""Exercise the public CLI with independent input bytes and reversible edits."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "scripts/query_geojson.mjs"


def run(source: Path, target: Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["node", str(CLI), str(source)] + ([str(target)] if target else []),
        cwd=source.parent, capture_output=True, timeout=120,
    )


def warehouse(source: Path, target: Path) -> None:
    # A site's courtyard is excluded. Move the site only on a valid retry.
    def site(x: int) -> dict:
        return {"type": "FeatureCollection", "features": [{
            "type": "Feature", "id": -42, "properties": {"id": "not a target"},
            "geometry": {"type": "Polygon", "coordinates": [
                [[x, 0], [x+8, 0], [x+8, 8], [x, 8], [x, 0]],
                [[x+2, 2], [x+2, 6], [x+6, 6], [x+6, 2], [x+2, 2]],
            ]},
        }]}

    def query(x: int) -> dict:
        return {"op": "query", "point": [x, 4]}

    move = {"op": "replace", "regions": site(10)}
    ambiguous = {**move, "id": "ambiguous"}
    operations = [
        query(1), query(4), ambiguous, query(1), query(11),
        {"op": "remove", "id": -42, "expected_revision": 0},
        {"op": "batch", "expected_revision": 1, "changes": [
            {"op": "remove", "id": -42}, {**ambiguous, "op": "insert"},
        ]},
        query(1), query(11),
        {"op": "batch", "expected_revision": 1, "changes": [move]},
        query(1), query(11), query(14), query(12),
        {**query(12), "include_boundary": False},
    ]
    raw = json.dumps({"regions": site(0), "operations": operations})
    source.write_text(raw.replace('"ambiguous"', '-42.0000000000000001'), encoding="utf-8")
    result = run(source, target)
    assert result.returncode == 1 and not result.stderr, result
    report = json.loads(target.read_bytes())
    rows = report["results"]
    assert len(rows) == 15 and report["ok"] and report["invariant_errors"] == []
    assert [i for i, row in enumerate(rows) if not row["ok"]] == [2, 5, 6]
    assert rows[6]["failed_change"] == 1
    assert [row["revision"] for row in rows] == [1] * 9 + [2] * 6
    assert [row["hits"] for row in rows if "hits" in row] == [
        [-42], [], [-42], [], [-42], [], [], [-42], [], [-42], [],
    ]
    assert rows[13]["decisions"][0]["boundary"]["ring"] == 1
    assert rows[14]["decisions"][0]["location"] == "OnBoundary"
    assert rows[9]["applied"] == 1 and report["revision"] == 2
    print("Warehouse workflow passed: 15 operations, 3 rejected, "
          "original and moved site, courtyard, boundary and valid retry.")


def main() -> None:
    if not __debug__:
        raise SystemExit("Run without Python optimization; this check requires assertions.")
    work = ROOT / "work/validation"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        directory = Path(tmp)
        source = directory / "request with spaces.json"
        target = directory / "result.json"
        original = (ROOT / "testdata/id-regression.json").read_bytes()
        valid = original.replace(b"1.0000000000000001", b"100e-2")
        assert original != valid
        source.write_bytes(valid)
        alias = directory / "alias.json"
        os.link(source, alias)
        for destination in [source, alias]:
            result = run(source, destination)
            assert result.returncode == 1 and b"same file" in result.stderr, result
            assert source.read_bytes() == alias.read_bytes() == valid
        target.write_bytes(b"previous output")
        for source_path, destination in [(directory, target), (source, directory)]:
            result = run(source_path, destination)
            assert result.returncode == 1 and b"regular file" in result.stderr
            assert source.read_bytes() == valid and target.read_bytes() == b"previous output"
        invalid = valid.replace(b'"properties":null', b'"properties":{"label":"\xff"}')
        assert b"\xff" in invalid
        source.write_bytes(invalid)
        result = run(source, target)
        assert result.returncode == 1 and b"UTF-8" in result.stderr, result
        assert not result.stdout and target.read_bytes() == b"previous output"
        # A rejected edit has a JSON result. A malformed suffix rejects the whole request.
        for payload, code, final_hits in [
            (original, 1, [1]), (valid, 0, []), (valid + b" {}", 1, None),
        ]:
            source.write_bytes(payload)
            result = run(source, target)
            assert result.returncode == code and not result.stdout, result
            assert source.read_bytes() == payload
            report = json.loads(target.read_bytes())
            if final_hits is None:
                assert report["ok"] is False and "results" not in report
            else:
                before, edit, after = report["results"]
                assert before["hits"] == [1] and before["revision"] == 1
                assert edit["ok"] is (code == 0) and after["hits"] == final_hits
                assert report["revision"] == after["revision"] == (2 if code == 0 else 1)
                assert report["invariant_errors"] == []
        warehouse(source, target)
        assert set(directory.iterdir()) == {source, target, alias}
        print("CLI file checks passed: same path, hard link, malformed UTF-8, "
              "fractional ID, equivalent integer, trailing document.")


if __name__ == "__main__":
    main()
