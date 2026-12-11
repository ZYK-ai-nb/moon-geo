"""Build a Node-only distribution and exercise it with the SDK absent from PATH."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import json
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "work"
ENTRY = """import {runFile} from './geojson-file.mjs';
import geo from './moon-geo.cjs';
runFile(() => geo.run);
"""
GUIDE = """# MoonGeo offline CLI

Extract the entire archive. Use Node 22 or newer in this directory.
The runtime only needs the local JavaScript files and input data.

    node scripts/query_geojson.mjs testdata/service-change.json result.json

In results[4].summary the total weight is 20 and the unassigned weight is 5.
An intentional error case is included.

    node scripts/query_geojson.mjs testdata/id-regression.json

Expect exit 1 and hits [1] before and after the rejected removal.
Exit 0 indicates success. Exit 1 can indicate individual operation errors.
Inspect each result. Exit 2 indicates command syntax errors.

Compiled from ZYK-ai-nb/moon-geo with the MoonBit standard library.
See LICENSE, LICENSE-core and NOTICE-core. Source and workflow documentation
are available at https://github.com/ZYK-ai-nb/moon-geo .
"""


def main():
    if not __debug__:
        raise SystemExit("Use Python assertions.")
    moon = Path(shutil.which("moon") or "").resolve()
    node = shutil.which("node")
    if not moon.is_file() or not node:
        raise SystemExit("Building requires moon and node.")
    core = Path(os.environ.get("MOON_HOME", moon.parent.parent)) / "lib/core"
    WORK.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK, prefix="portable-") as tmp:
        folder = Path(tmp)
        build = folder / "build"
        subprocess.run([str(moon), "build", "app", "--target", "js", "--release",
                        "--deny-warn", "--target-dir", str(build)], cwd=ROOT, check=True)
        archive = folder / "moon-geo-node.zip"
        with ZipFile(archive, "w", compression=ZIP_DEFLATED) as z:
            z.write(build/"js/release/build/app/app.js", "scripts/moon-geo.cjs")
            z.writestr("scripts/query_geojson.mjs", ENTRY)
            z.writestr("README.md", GUIDE)
            for name in ["scripts/geojson-file.mjs", "testdata/id-regression.json",
                         "testdata/service-change.json", "testdata/atomic-edits.json", "LICENSE"]:
                z.write(ROOT/name, name)
            for name in ("LICENSE", "NOTICE"):
                z.write(core/name, name+"-core")
        home = folder / "offline copy"
        with ZipFile(archive) as z:
            z.extractall(home)
        env = {**os.environ, "PATH": "", "MOON_HOME": str(folder / "no-sdk")}
        for request, code in [("service-change", 0), ("id-regression", 1), ("atomic-edits", 0)]:
            original = home/"testdata"/(request+".json")
            target = folder / (request+".out")
            command = [node, str(home/"scripts/query_geojson.mjs"), str(original), str(target)]
            proc = subprocess.run(command, cwd=folder, env=env, capture_output=True, timeout=60)
            assert proc.returncode == code, proc.stderr
            result = json.loads(target.read_bytes())
            assert result["ok"] and not result["invariant_errors"]
            rows = result["results"]
            if request == "id-regression":
                assert rows[0]["hits"] == rows[2]["hits"] == [1]
                assert not rows[1]["ok"] and result["revision"] == 1
            elif request == "service-change":
                summary = rows[4]["summary"]
                assert summary["unassigned_weight"] == 5
                assert [(x["id"], x["weight"]) for x in summary["regions"]] == [(11, 4), (12, 11)]
            else:
                assert [r["hits"] for r in rows if "hits" in r] == [[2], [3], [2,3], []]
            assert original.read_bytes() == (ROOT/"testdata"/original.name).read_bytes()
        archive.replace(WORK/archive.name)
        print("Verified extracted Node CLI without SDK on PATH: service change, exact IDs, atomic edits.")
        print(WORK/archive.name)


if __name__ == "__main__":
    main()
