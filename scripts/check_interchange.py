"""Cross-check an isolated downstream consumer with Shapely/GEOS, offline."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import shapely


ROOT = Path(__file__).resolve().parents[1]
CASES = [
    "POINT (1.2345678901234567 -0.125)",
    "LINESTRING (0 0, 1 2, -3 4, 5 6)",
    "POLYGON ((0 0,8 0,8 8,0 8,0 0),(2 2,2 6,6 6,6 2,2 2))",
    "MULTIPOINT ((1 0),(2 3))",
    "MULTILINESTRING ((0 0,1 1),(1 1,3 2))",
    "MULTIPOLYGON (((0 0,2 0,2 2,0 0)),((8 0,10 0,10 2,8 0)))",
    "GEOMETRYCOLLECTION (POINT EMPTY,LINESTRING (1 2,3 4),GEOMETRYCOLLECTION (POINT (1 2)))",
    "POINT EMPTY", "LINESTRING EMPTY", "POLYGON EMPTY", "MULTIPOINT EMPTY",
    "MULTILINESTRING EMPTY", "MULTIPOLYGON EMPTY", "GEOMETRYCOLLECTION EMPTY",
]


def main():
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="interop-", dir=work) as tmp:
        workspace = Path(tmp)
        library = workspace / "library"
        shutil.copytree(ROOT, library, ignore=shutil.ignore_patterns(
            "work", "deliverables", "_build", ".git", ".mooncakes", "__pycache__"))
        app = workspace / "consumer"
        app.mkdir()
        (workspace / "moon.work").write_text('members = ["library", "consumer"]\n')
        version = next(line.split('"')[1] for line in (ROOT / "moon.mod").read_text().splitlines()
                       if line.startswith("version ="))
        (app / "moon.mod").write_text(
            f'name = "example/interop"\nimport {{ "ZYK-ai-nb/moon-geo@{version}" }}\n')
        lines = ['fn main raise {']
        expected = []
        for case in CASES:
            shape = shapely.from_wkt(case)
            for big in (False, True):
                for extended in (False, True):
                    geom = shapely.set_srid(shape, 4326) if extended else shape
                    wire = shapely.to_wkb(geom, hex=True, byte_order=int(not big),
                                          output_dimension=2, include_srid=extended)
                    codec = "ewkb" if extended else "wkb"
                    text = "ewkt" if extended else "wkt"
                    source = ("SRID=4326;" if extended else "") + case
                    lines.append(f'  println(@io.to_hex_{codec}(@io.parse_{text}({json.dumps(source)}), '
                                 f'big_endian={str(big).lower()}))')
                    lines.append(f'  println(@io.to_{text}(@io.parse_hex_{codec}("{wire}")))')
                    expected.append((wire, geom, extended))
        lines.append('}')
        (app / "main.mbt").write_text("\n".join(lines) + "\n", encoding="utf-8")
        (app / "moon.pkg").write_text('import { "ZYK-ai-nb/moon-geo/interchange" @io }\npkgtype(kind: "executable")\n')
        result = subprocess.run(["moon", "run", "consumer", "--target", "js", "--deny-warn"],
                                cwd=workspace, encoding="utf-8", capture_output=True)
        if result.returncode:
            raise SystemExit(result.stderr or result.stdout)
        actual = result.stdout.splitlines()
        if len(actual) != 2 * len(expected):
            raise SystemExit(f"unexpected output count {len(actual)}")
        for i, (wire, geom, extended) in enumerate(expected):
            binary, text = actual[2*i:2*i+2]
            if binary != wire:
                raise SystemExit(f"case {i}: MoonBit WKB differs from GEOS")
            if extended:
                if not text.startswith("SRID=4326;"):
                    raise SystemExit(f"case {i}: lost the SRID")
                text = text.split(";", 1)[1]
            if not shapely.equals_exact(geom, shapely.from_wkt(text), tolerance=0):
                raise SystemExit(f"case {i}: WKT output changed a geometry")
        print(f"Shapely {shapely.__version__}, GEOS {shapely.geos_version_string}: "
              f"{len(expected)} matching WKB/EWKB byte sequences and WKT/EWKT readbacks.")


if __name__ == "__main__":
    main()
