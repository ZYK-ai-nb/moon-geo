"""Test the README snippets from an isolated local consumer; never publish."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def guide_examples(include_session: bool = True) -> list[str]:
    blocks = []
    guides = [("service-changes", 1), ("interchange", 2),
              ("spatial-queries", 1), ("revisions", 1)]
    if include_session:
        guides.append(("atlas", 1))
    for name, count in guides:
        content = (ROOT / f"docs/{name}.md").read_text(encoding="utf-8")
        tests = re.findall(r'```(?:moonbit|mbt)\s+(test ".*?)```', content, re.S)
        if len(tests) != count:
            raise SystemExit(f"Expected {count} usable examples in {name}, found {len(tests)}")
        blocks.extend(tests)
    return blocks


def write_id_replay(consumer: Path) -> None:
    """Send the original numeric spellings to the public MoonBit interface."""
    request = (ROOT / "testdata/id-regression.json").read_text(encoding="utf-8")
    token = "1.0000000000000001"
    if request.count(token) != 1:
        raise ValueError("The regression fixture must contain the original decimal exactly once")
    # Quote entire request strings for MoonBit. Parsing the request in Python
    # would lose the last digit before the library ever received the input.
    control = request.replace(token, "100e-2")
    source = f'''///|
test "an exact integer deletes only its own region; a rounded alias is rejected" {{
  let invalid = {json.dumps(request)}
  let valid = {json.dumps(control)}
  for (accepted, input) in [(false, invalid), (true, valid)] {{
    let doc = @json.parse(@wf.run(input))
    guard doc is Object(report) &&
      report.get("results") is Some(Array([Object(before), Object(edit), Object(after)])) else {{
      fail("missing ordered results")
    }}
    let rev = if accepted {{ 2 }} else {{ 1 }}
    let expected : Array[Int32] = if accepted {{ [] }} else {{ [1] }}
    assert_eq(report.get("ok"), Some(Json(true)))
    assert_true(report.get("invariant_errors") is Some(Array([])))
    assert_eq(before.get("hits"), Some(Json([1])))
    assert_eq(before.get("revision"), Some(Json(1)))
    assert_eq(edit.get("ok"), Some(Json(accepted)))
    if accepted {{
      assert_eq(edit.get("changed"), Some(Json(true)))
    }} else {{
      assert_eq(edit.get("message"), Some(Json("expected integer")))
    }}
    assert_eq(edit.get("revision"), Some(Json(rev)))
    assert_eq(after.get("ok"), Some(Json(true)))
    assert_eq(after.get("hits"), Some(Json(expected)))
    assert_eq(after.get("revision"), Some(Json(rev)))
    assert_eq(report.get("revision"), Some(Json(rev)))
  }}
}}
'''
    (consumer / "id_replay_test.mbt").write_text(source, encoding="utf-8")


def main() -> None:
    if not __debug__:
        raise SystemExit("Run without Python optimization; this check requires assertions.")
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix="consumer-", dir=work))
    library = workspace / "library"
    excluded = {"_build", "work", "deliverables", ".git", ".mooncakes", ".moonagent", "__pycache__"}
    for folder, dirs, files in os.walk(ROOT):
        dirs[:] = [name for name in dirs if name not in excluded]
        for name in files:
            source = Path(folder) / name
            target = library / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    metadata = (ROOT / "moon.mod").read_text(encoding="utf-8")
    module = re.search(r'^name\s*=\s*"([^"]+)"', metadata, re.M).group(1)
    version = re.search(r'^version\s*=\s*"([^"]+)"', metadata, re.M).group(1)
    consumer = workspace / "consumer"
    consumer.mkdir()
    (workspace / "moon.work").write_text('members = ["library", "consumer"]\n', encoding="utf-8")
    (consumer / "moon.mod").write_text(
        f'name = "test/moongeo-consumer"\nimport {{ "{module}@{version}" }}\npreferred_target = "wasm"\n', encoding="utf-8"
    )
    (consumer / "moon.pkg").write_text(
        f'import {{ "{module}" @geo, "{module}/geojson" @gj, "{module}/interchange" @io, '
        f'"{module}/spatialjoin" @join, "{module}/workflow" @wf, "moonbitlang/core/json" }} for "test"\n',
        encoding="utf-8")
    write_id_replay(consumer)
    blocks = re.findall(r"```mbt nocheck\s*(.*?)```", (ROOT / "README.mbt.md").read_text(encoding="utf-8"), re.S)
    assert len(blocks) == 4, "expected four README examples including apply_batch"
    blocks.extend(guide_examples())
    (consumer / "readme_examples_test.mbt").write_text("\n\n".join(blocks) + "\n", encoding="utf-8")
    logs = work / "validation"
    logs.mkdir(exist_ok=True)
    for backend in ("wasm", "wasm-gc", "js"):
        command = ["moon", "test", "consumer", "--target", backend, "--deny-warn"]
        result = subprocess.run(command, cwd=workspace, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        (logs / f"consumer-{backend}.log").write_text("$ " + " ".join(command) + "\n" + result.stdout, encoding="utf-8")
        print(f"consumer {backend}: {result.stdout.strip()}")
        if result.returncode:
            raise SystemExit(result.returncode)
    print(f"Consumer checks passed: {len(blocks)} examples and the ID replay on three backends.")


if __name__ == "__main__":
    main()
