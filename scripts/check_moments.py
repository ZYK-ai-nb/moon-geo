"""Independent binary-rational area and centroid oracle. Generated tests stay in work/."""
from fractions import Fraction
from pathlib import Path
import math
import random
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def binary(value):
    bits, = struct.unpack(">Q", struct.pack(">d", float(value)))
    return f"{bits}UL.reinterpret_as_double()"


def point(x, y):
    return f"Point::new({binary(x)}, {binary(y)})"


def triangles():
    rng = random.Random(3812)
    for i in range(90):
        def axis():
            return [Fraction(math.ldexp(rng.uniform(-1, 1), rng.randint(-1069, 328))) for _ in range(3)]
        x, y = axis(), axis()
        area = ((x[1]-x[0])*(y[2]-y[0]) - (x[2]-x[0])*(y[1]-y[0])) / 2
        if not area:
            raise RuntimeError("unexpected collinear fixture")
        center = "None" if not float(area) else "Some(" + point(sum(x)/3, sum(y)/3) + ")"
        vertices = ", ".join(point(a, b) for a, b in zip(x, y, strict=True))
        yield f'''///|
test "independent rational triangle {i}" {{
  let ring = [{vertices}]
  assert_eq(signed_area(ring), {binary(area)})
  let polygon = Polygon::new(ring)
  assert_eq(polygon.area(), {binary(abs(area))})
  assert_eq(polygon.centroid(), {center})
}}'''


def main():
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work, prefix="moments-") as tmp:
        folder = Path(tmp)
        for p in [ROOT / "moon.mod", ROOT / "moon.pkg", *ROOT.glob("*.mbt")]:
            shutil.copyfile(p, folder / p.name)
        (folder/"formula_wbtest.mbt").write_text("\n\n".join(triangles())+"\n", encoding="utf-8")
        for backend in ("wasm", "wasm-gc", "js"):
            print(f"{backend}: Fraction seed 3812, 90 triangle areas and centroids", flush=True)
            subprocess.run(["moon", "test", "formula_wbtest.mbt",
                            "--target", backend, "--deny-warn"],
                           check=True, cwd=folder, timeout=180)


if __name__ == "__main__":
    main()
