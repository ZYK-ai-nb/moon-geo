"""Run fixed-version package APIs on shared geometry/index tasks.

Downloads upstream snapshots into ignored work/ and never edits their sources.
This checks the tested API paths, not overall correctness or speed rankings.
"""
import argparse
import hashlib
from pathlib import Path
import io
import json
import os
import re
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile

if not __debug__:
    raise SystemExit("Run without Python optimization; package comparisons require assertions.")

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {
    "kit": ("cn-xjr/moongeokit", "0300c9cd7600c255011ddae96c9f7d929679e18a"),
    "rbush": ("tc-adventureking/moon-rbush", "ed1ed14457b4b1965c5666b819d49a1f1c5acabb"),
    "geometry": ("walkzzz/moon-geometry", "2b59b8b953ecf8764ef6009dc2f7697f2eec539a"),
}

# Hash the file contents and relative paths as extracted, excluding zip
# timestamps and the GitHub-generated top-level directory name.
DIGESTS = {
    "kit": "36df5765df0b09757cdd9134580ca92f576361e4c2c683519ea13505ca332f10",
    "rbush": "68fb73f67081e172ef5d445de03e95338e68f45c0358507eee620e45edb53241",
    "geometry": "651d87d2016e413f99a133541ab5b96c4db843f77f3a19f60d54239a2312c37f",
}


def verify_snapshot(folder, name):
    files = sorted(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(folder).as_posix()}\n"
                   for p in folder.rglob("*") if p.is_file())
    if hashlib.sha256("".join(files).encode()).hexdigest() != DIGESTS[name]:
        raise ValueError(f"Snapshot mismatch for {name} at {folder}")


def check_delivery(rows):
    # Hand-calculated point membership independent of the three API paths.
    before = [[7], [], [7], [7], [7], [7], [7], []]
    split = [[11], [], [11, 12], [12], [11], [11], [11, 12], []]
    overlap = [[11], [], [11, 12, 13], [12, 13], [11], [11], [11, 12], []]
    strict_split = [[11], [], [], [12], [], [], [], []]
    expected = [
        (before, [7], [15], 5),
        ([[7], [], [7], [7], [], [], [], []], [7], [15], 5),
        (split, [12, 11], [4, 11], 5),
        (strict_split, [12, 11], [4, 8], 8),
        (overlap, [13, 12, 11], [4, 0, 11], 5),
        ([[11], [], [13], [12, 13], [], [], [], []], [13, 12, 11], [4, 0, 11], 5),
        (split, [11, 12], [7, 8], 5),
        (strict_split, [11, 12], [4, 8], 8),
    ]
    for i, (row, (hits, priority, weights, unassigned)) in enumerate(zip(rows, expected, strict=True)):
        assert row["revision"] == i // 2 + 1 and row["include_boundary"] is (i % 2 == 0), (i, row)
        assert row["priority"] == priority, (i, row)
        assert row["hits"] == hits, (i, row["hits"])
        assert row["assigned"] == [[n for n in priority if n in match][:1] for match in hits], (i, row)
        assert [n["id"] for n in row["totals"]] == sorted(priority), (i, row)
        assert [n["weight"] for n in row["totals"]] == weights, (i, row)
        assert row["unassigned"] == unassigned and sum(weights) + unassigned == 20, (i, row)


def snapshot(folder, repository, commit):
    data = urllib.request.urlopen(f"https://api.github.com/repos/{repository}/zipball/{commit}", timeout=60).read()
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for info in archive.infolist():
            parts = Path(info.filename).parts[1:]
            if not parts or info.is_dir():
                continue
            target = folder.joinpath(*parts).resolve()
            if not target.is_relative_to(folder.resolve()):
                raise ValueError("unsafe archive path")
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(info))


def main():
    # A separate toolchain can be selected without changing the user's installation.
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--moon-home", type=Path)
    parser.add_argument("--snapshots", type=Path, help="Reuse an earlier comparison workspace offline.")
    args = parser.parse_args()
    if args.moon_home:
        toolchain = args.moon_home.resolve()
        os.environ["MOON_HOME"] = str(toolchain)
        os.environ["PATH"] = str(toolchain / "bin") + os.pathsep + os.environ["PATH"]
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix="package-comparison-", dir=work))
    for name, (repository, commit) in SOURCES.items():
        if args.snapshots:
            shutil.copytree(args.snapshots / name, workspace / name)
        else:
            snapshot(workspace / name, repository, commit)
        verify_snapshot(workspace / name, name)
    ignore = shutil.ignore_patterns(".git", "_build", "work", "deliverables", ".mooncakes", "__pycache__")
    shutil.copytree(ROOT, workspace / "geo", ignore=ignore)
    consumer = workspace / "consumer"
    consumer.mkdir()
    (workspace / "moon.work").write_text('members = ["geo", "kit", "rbush", "geometry", "consumer"]\n', encoding="utf-8")
    # Local workspaces select the fixed snapshots, preserving upstream module names.
    version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text(encoding="utf-8"), re.M).group(1)
    (consumer / "moon.mod").write_text(f'name = "test/moongeo-comparison"\nimport {{ "ZYK-ai-nb/moon-geo@{version}", "cn-xjr/moongeokit@0.3.0", "tc-adventureking/rbush@0.1.0", "walkzzz/moon-geometry@0.252.0" }}\n', encoding="utf-8")
    (consumer / "moon.pkg").write_text(
        'import { "ZYK-ai-nb/moon-geo" @geo, "ZYK-ai-nb/moon-geo/spatialjoin" @join, '
        '"cn-xjr/moongeokit" @kit, "tc-adventureking/rbush" @rb, '
        '"walkzzz/moon-geometry/base/core" @mgcore, "walkzzz/moon-geometry/base/robust_inter" @mgri, '
        '"walkzzz/moon-geometry/geometry/polygon_holes" @mgholes, '
        '"walkzzz/moon-geometry/io/geojson_io" @mgjson }\npkgtype(kind: "executable")\n', encoding="utf-8")
    for program in ("main.mbt", "delivery.mbt"):
        shutil.copyfile(ROOT / "testdata/comparison" / program, consumer / program)
    result = subprocess.run(["moon", "run", "consumer", "--target", "js"], cwd=workspace, text=True,
                            encoding="utf-8", stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    log = work / "validation"
    log.mkdir(exist_ok=True)
    (log / "package-comparison.log").write_text(result.stdout + "\n" + result.stderr, encoding="utf-8")
    if result.returncode:
        print(result.stderr)
        raise SystemExit(result.returncode)
    observed = json.loads(result.stdout)
    check_delivery(observed["delivery"])
    assert observed["grid_queries_matched"] == 256
    assert observed["delete_then_query_matched"]
    assert observed["hole_workflow_matched"]
    assert observed["moon_geometry_hole_queries_matched"] == 3
    assert observed["moon_geometry_geojson_polygon_parsed"]
    assert observed["geokit_direction"] == 0 and observed["moongeo_direction"] == -1
    assert observed["far_insert_moongeo"] and observed["far_insert_rbush"]
    assert not observed["far_insert_geokit_fixed_grid"]
    assert observed["far_insert_geokit_linear"]
    version = subprocess.check_output(["moon", "version", "--all"], env=os.environ, text=True, encoding="utf-8")
    report = {"snapshots": SOURCES, "source_digests": DIGESTS, "target": "js",
              "toolchain": version, "observed": observed,
              "scope": "Shared inputs. RBush candidates are filtered using moon-geometry. The two alternate adapters implement priority and weighting in the consumer. No timing or full-feature ranking.",
              "workspace": str(workspace)}
    (log / "package-comparison.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({k: v for k, v in observed.items() if k != "delivery"}, indent=2))
    print("Delivery: 4 revisions x 2 boundary policies x 8 points matched all three paths.")


if __name__ == "__main__":
    main()
