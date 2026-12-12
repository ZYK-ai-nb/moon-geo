"""Produce one offline HTML file, including the compiled MoonBit workflow."""
from pathlib import Path
import html
import json
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "work/atlas-build"
OUTPUT = ROOT / "work/atlas/MoonGeo.html"


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def main():
    moon = Path(shutil.which("moon") or "").resolve()
    if not moon.is_file():
        raise SystemExit("Build with the MoonBit SDK on PATH.")
    core = Path(os.environ.get("MOON_HOME", moon.parent.parent)) / "lib/core"
    subprocess.run([str(moon), "build", "app", "--target", "js", "--release",
                    "--deny-warn", "--target-dir", str(BUILD)], cwd=ROOT, check=True)
    engine = read(BUILD / "js/release/build/app/app.js")
    if "require(" in engine or "exports.openLayer" not in engine:
        raise SystemExit("Expected a self-contained MoonBit CommonJS module.")
    delivery = read("testdata/service-change.json")
    data = dict(regions=read("atlas/data/regions.json"), places=read("atlas/data/places.json"),
                context=json.loads(read("atlas/data/context.json")), delivery=delivery,
                orders=json.dumps(json.loads(delivery)["operations"][4]["points"]),
                regression=read("testdata/id-regression.json"))
    parts = {
        "styles": read("atlas/atlas.css"),
        "core": "const engine=(()=>{const exports={};\n" + engine + "\nreturn exports;})();",
        "data": "const DATA=" + json.dumps(data, ensure_ascii=False).replace("<", "\\u003c") + ";",
        "ui": read("atlas/atlas.js"),
    }
    page = read("atlas/index.html")
    for key, source in parts.items():
        mark = "/* " + key + " */"
        if page.count(mark) != 1 or "</script" in source.lower() or "</style" in source.lower():
            raise SystemExit(f"Invalid offline template or unsafe inline content: {key}")
        page = page.replace(mark, source)
    notices = ["MoonGeo — https://github.com/ZYK-ai-nb/moon-geo", read("LICENSE"),
               "Data from Natural Earth — https://www.naturalearthdata.com/",
               "MoonBit core", read(core / "NOTICE"), read(core / "LICENSE")]
    credits = '<template id="licenses"><pre>' + html.escape("\n\n".join(notices)) + "</pre></template>"
    page = page.replace("</body>", credits + "\n</body>")
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text(page, encoding="utf-8", newline="\n")
    print(f"Offline atlas: {OUTPUT} ({OUTPUT.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
