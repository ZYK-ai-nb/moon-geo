"""Build an offline Mooncakes candidate and test its actual contents.

Run from a Git checkout. This does not publish or use a registry dependency.
"""
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]


def main() -> None:
    if not __debug__:
        raise SystemExit("Run without Python optimization; downstream checks need assertions.")
    if not (ROOT / ".git").exists():
        raise SystemExit("Run from the MoonGeo Git checkout to compare with tracked files.")
    listing = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT)
    expected = {s for s in listing.decode("utf-8").split("\0") if s and not s.startswith(".")}
    if not {"LICENSE", "moon.mod", "workflow/workflow.mbt",
            "internal/jsonint/jsonint.mbt", "scripts/query_geojson.mjs",
            "scripts/geojson-file.mjs", "scripts/build_portable.py"} <= expected:
        raise SystemExit("Incomplete Git source manifest")
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix="package-check-", dir=work))
    subprocess.run(["moon", "package", "--frozen", "--target-dir", str(stage / "build")],
                   cwd=ROOT, check=True)
    archives = list((stage / "build/publish").glob("*.zip"))
    if len(archives) != 1:
        raise SystemExit(f"Expected one new archive, got {archives}")
    archive = archives[0]
    package = stage / "unpacked"
    with ZipFile(archive) as contents:
        files = contents.namelist()
        if len(files) != len(set(files)) or set(files) != expected:
            raise SystemExit(f"Wrong package contents. Missing: {sorted(expected - set(files))}; "
                             f"extra: {sorted(set(files) - expected)}; total: {len(files)}")
        for name in files:
            if contents.read(name) != (ROOT / name).read_bytes():
                raise SystemExit(f"Package differs from checkout: {name}")
        contents.extractall(package)
    print(f"Matched {len(files)} files. SHA256 {sha256(archive.read_bytes()).hexdigest()}", flush=True)
    for script in ["check_consumer", "check_request_files", "check_exact_ids", "check_atomic_edits",
                   "check_service_change", "build_portable", "build_atlas"]:
        subprocess.run([sys.executable, f"scripts/{script}.py"], cwd=package, check=True)
    print(f"Offline archive verified: {archive}")


if __name__ == "__main__":
    main()
