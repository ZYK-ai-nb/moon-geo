"""Check the distributed offline HTML through public UI controls in Chromium."""
from pathlib import Path
import json
import shutil

from playwright.sync_api import sync_playwright
from build_atlas import OUTPUT, ROOT, main as build


def check(page):
    def click(name):
        page.locator("#" + name).click()

    def text(name):
        return page.locator("#" + name).inner_text()

    def expect(name, fragment):
        actual = text(name)
        assert fragment in actual, (name, fragment, actual[:300])

    def download(name):
        with page.expect_download() as result:
            click(name)
        return result.value.path().read_text(encoding="utf-8")

    def upload(kind, data):
        with page.expect_file_chooser() as chooser:
            click(kind)
        chooser.value.set_files(dict(name="input.geojson", mimeType="application/geo+json",
                                     buffer=data.encode("utf-8")))
        page.wait_for_function(
            """() => !document.querySelector('#notice').hidden &&
                /导入|载入/.test(document.querySelector('#notice').textContent)""")

    def draw():
        for x, y in [(390, 180), (510, 205), (435, 285)]:
            page.locator("#scene").click(position={"x": x, "y": y})

    expect("counts", "71 / 72")
    expect("place", "Bloemfontein")
    assert page.locator(".city").count() == 72
    baseline = json.loads(download("save"))
    assert baseline["revision"] == 9
    click("outside")
    expect("place", "Mossel Bay")
    expect("status", "待核对")
    click("regression")
    expect("caption", "误删回归通过")
    expect("details", "[1] → [1]")
    expect("details", "[1] → []")
    click("close")
    click("scenario")
    expect("details", "命中变化 26")
    expect("details", "71 → 45 / 72")
    assert json.loads(download("save")) == baseline
    click("cancel")
    assert json.loads(download("save")) == baseline
    click("scenario")
    click("apply")
    expect("rev", "版本 10")
    expect("counts", "45 / 72")
    assert page.locator("#scenario").is_disabled()
    click("undo")
    assert json.loads(download("save")) == dict(baseline, revision=11)
    assert page.locator("#undo").is_disabled()
    expect("counts", "71 / 72")

    page.select_option("#dataset", "delivery")
    click("scenario")
    expect("details", "#103")
    click("apply")
    expect("coordinates", "分配 #12")
    expect("status", "位于边界")
    report = download("report")
    assert "9007199254740993" in report
    data = json.loads(report)["results"][0]
    assert data["points"]["features"][2]["moon_geo"]["assigned"] == [12]
    assert [r["weight"] for r in data["summary"]["regions"]] == [4, 11]
    click("edges")
    expect("counts", "2 / 4")
    click("edges")
    expect("counts", "3 / 4")
    checkpoint = download("save")
    upload("import", checkpoint)
    expect("notice", "已载入")
    assert download("save") == checkpoint

    click("add")
    page.fill("#newId", "1.0000000000000001")
    draw()
    click("preview")
    expect("notice", "fractional")
    assert page.locator("#apply").is_hidden() and download("save") == checkpoint
    page.fill("#newId", "100e-2")
    click("preview")
    click("apply")
    inserted = json.loads(download("save"))
    assert [f["id"] for f in inserted["regions"]["features"]] == [1, 11, 12]
    page.locator('.layer[data-id="1"]').click()
    click("edit")
    draw()
    click("preview")
    click("apply")
    edited = json.loads(download("save"))
    assert edited["revision"] == inserted["revision"] + 1
    assert edited["regions"]["features"][0] != inserted["regions"]["features"][0]
    click("remove")
    click("apply")
    assert json.loads(download("save"))["regions"] == json.loads(checkpoint)["regions"]
    click("undo")
    assert json.loads(download("save"))["regions"] == edited["regions"]

    # Leave a valid layer in memory and reject a fractional alias both in
    # bare GeoJSON and in a snapshot. The original region must stay usable.
    fixture = json.loads((ROOT / "testdata/id-regression.json").read_bytes())
    valid = json.dumps(fixture["regions"])
    upload("import", valid)
    expect("notice", "已载入")
    before = download("save")
    for source in [valid, before]:
        bad = source.replace('"id": 1', '"id": 1.0000000000000001').replace(
            '"id":1,', '"id":1.0000000000000001,')
        assert bad != source
        upload("import", bad)
        expect("notice", "未导入")
        expect("notice", "非整数")
        assert download("save") == before
    upload("import", valid.replace('"id": 1', '"id": 1,"id": 2'))
    expect("notice", "duplicate JSON object key")
    assert download("save") == before
    page.locator("#scene").click(position={"x": 565, "y": 417})
    expect("match", "#1")
    order = dict(type="Feature", id=123, properties=dict(order=9007199254740993),
                 geometry=dict(type="Point", coordinates=[1, 1]))
    raw = json.dumps(dict(type="FeatureCollection", features=[order]))
    upload("samples", raw)
    expect("counts", "1 / 1")
    joined = download("report")
    assert "9007199254740993" in joined
    assert json.loads(joined)["results"][0]["points"]["features"][0]["moon_geo"]["assigned"] == [1]
    upload("samples", raw.replace('"id": 123', '"id": 123.0000000000000001'))
    expect("notice", "未导入")
    assert download("report") == joined


def main():
    if not __debug__:
        raise SystemExit("Run without Python optimization.")
    build()
    errors = []
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=shutil.which("google-chrome"))
        context = browser.new_context(offline=True, accept_downloads=True)
        context.on("request", lambda req: errors.append(req.url) if req.url.startswith("http") else None)
        for width, height in [(1440, 880), (390, 844)]:
            page = context.new_page()
            page.on("pageerror", lambda err: errors.append(str(err)))
            page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)
            page.set_default_timeout(8000)
            page.set_viewport_size(dict(width=width, height=height))
            page.goto(OUTPUT.as_uri())
            assert not errors, errors
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            # Record the settled map, independently of the selected row's
            # background transition and the speed of the build host.
            page.screenshot(path=ROOT / f"work/atlas-build/atlas-{width}.png",
                            full_page=True, animations="disabled")
            if width == 1440:
                check(page)
            else:
                page.locator("#scenario").click()
                assert "71 → 45" in page.locator("#details").inner_text()
                page.locator("#apply").click()
                assert "45 / 72" in page.locator("#counts").inner_text()
                page.locator("#undo").click()
                assert "71 / 72" in page.locator("#counts").inner_text()
            assert not errors, errors
            page.close()
        print(f"Offline Chromium {browser.version}: desktop and mobile viewport checks passed.")
        context.close()
        browser.close()


if __name__ == "__main__":
    main()
