"""Rebuild the small offline study from pinned Natural Earth files. Development only."""
from pathlib import Path
from urllib.request import urlopen
import argparse
import hashlib
import json

ROOT = Path(__file__).resolve().parents[1]
PIN = "ca96624a56bd078437bca8184e78163e5039ad19"
BASE = f"https://raw.githubusercontent.com/nvkelso/natural-earth-vector/{PIN}/geojson"
SOURCES = {
    "50m_admin_1_states_provinces": "69a0e06e640b2d505858ae1cb63034e4677f3000b35a98e16312932b98c426b9",
    "10m_populated_places_simple": "fd3fa867a320cbd5c5b6bb5bc550afeec2939fb2cef688e508007282a55ac42f",
    "50m_admin_0_countries": "3e458fc036ad0a66411f2c1e6cac49c5d7bfb81cb1123bc513b22511a2b7fdeb",
}


def read(name, cache):
    target = cache / (name + ".json")
    if target.is_file():
        data = target.read_bytes()
    else:
        with urlopen(f"{BASE}/ne_{name}.geojson", timeout=90) as response:
            data = response.read()
    if hashlib.sha256(data).hexdigest() != SOURCES[name]:
        raise ValueError(f"{name} hash mismatch")
    target.write_bytes(data)
    return json.loads(data)["features"]


def collection(items):
    return dict(type="FeatureCollection", features=items)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=ROOT/"work/natural-earth")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)

    states, places, countries = [read(key, args.cache) for key in SOURCES]
    regions, samples = [], []
    for f in sorted((f for f in states if f["properties"]["adm0_a3"] == "ZAF"),
                    key=lambda f: f["properties"]["adm1_code"]):
        p = f["properties"]
        regions.append(dict(type="Feature", id=len(regions)+1, geometry=f["geometry"],
                            properties=dict(name=p["name_zh"], original=p["name"], code=p["adm1_code"])))
    for f in places:
        p = f["properties"]
        if p["adm0_a3"] == "ZAF":
            samples.append(dict(type="Feature", id=p["ne_id"], properties={"name":p["name"]},
                                geometry=f["geometry"]))
    samples.sort(key=lambda f:f["id"])
    # Only a backdrop, never fed to the assignment algorithm.
    neighbors = {f["properties"]["ADM0_A3"]:f["geometry"] for f in countries
                 if f["properties"]["ADM0_A3"] in {"NAM","BWA","ZWE","MOZ","SWZ","LSO"}}
    if (len(regions),len(samples),len(neighbors)) != (9,72,6):
        raise ValueError("source selection changed")
    files = {"regions":collection(regions), "places":collection(samples), "context":neighbors}
    for key, data in files.items():
        text = json.dumps(data,ensure_ascii=False,separators=(",",":"),allow_nan=False)
        path = ROOT / "atlas" / "data" / (key+".json")
        if args.check:
            if path.read_text(encoding="utf-8").strip() != text:
                raise ValueError(f"outdated {path.name}")
        else:
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_bytes((text+"\n").encode("utf-8"))
        print(key,hashlib.sha256(text.encode("utf-8")).hexdigest())


if __name__ == "__main__":
    main()
