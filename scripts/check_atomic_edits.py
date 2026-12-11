"""Compare the file workflow with an independent copy-on-write rectangle model."""
from __future__ import annotations

import json
import random

from check_workflow_contract import (
    ROOT, Box, cli_case, collection, contains, error_result, feature, write_json,
)


def rect(slot: int) -> Box:
    return slot * 3, 0, slot * 3 + 2, 2


def main() -> None:
    directory = ROOT / "work/validation/atomic-edits"
    directory.mkdir(parents=True, exist_ok=True)
    demo = (ROOT / "testdata/atomic-edits.json").read_text(encoding="utf-8")
    result = cli_case(directory, "service-split", demo, 0)
    assert result["revision"] == 2 and result["invariant_errors"] == []
    assert result["results"][0]["applied"] == 3
    assert [q["hits"] for q in result["results"][1:]] == [[2], [3], [2, 3], []]
    regression = (ROOT / "testdata/id-regression.json").read_text(encoding="utf-8")
    result = cli_case(directory, "precision-loss", regression, 1, stdout=True)
    before, rejected, after = result["results"]
    error_result(rejected, message="expected integer")
    assert before == after and after["hits"] == [1]
    assert result["revision"] == rejected["revision"] == 1

    rng = random.Random(20261211)
    initial = {i: rect(i) for i in range(20)}
    live = dict(initial)
    revision = len(live)
    operations = []
    expected = []
    commits = 0
    for step in range(100):
        trial = live.copy()
        edits = []
        for _ in range(rng.randint(2, 7)):
            identifier = rng.randrange(32)
            if identifier in trial and rng.randrange(2):
                edits.append({"op": "remove", "id": identifier})
                del trial[identifier]
            else:
                op = "replace" if identifier in trial else "insert"
                box = rect(rng.randrange(24))
                edits.append({"op": op, "regions": collection([feature(identifier, box)])})
                trial[identifier] = box
        # Deliberate conflicts after valid edits exercise late rollback paths.
        version = revision
        mode = step % 5
        if mode == 2:
            version -= 1
        elif mode == 3:
            edits.append({"op": "remove", "id": 999})
        elif mode == 4:
            identifier = next(iter(trial), 999)
            if not trial:
                edits.append({"op": "remove", "id": identifier})
            else:
                edits.append({"op": "insert", "regions": collection([feature(identifier, rect(0))])})
        operations.append({"op": "batch", "expected_revision": version, "changes": edits})
        if mode < 2:
            live = trial
            revision += 1
            commits += 1
            expected.append({"ok": True, "revision": revision, "applied": len(edits)})
        else:
            expected.append({"ok": False, "revision": revision,
                             **({"failed_change": len(edits) - 1} if mode != 2 else {})})
        # Probe every possible final cell, including vacated cells.
        for slot in range(24):
            point = [slot * 3 + 1, 1]
            operations.append({"op": "query", "point": point})
            hits = sorted(i for i, box in live.items() if contains(box, point, True))
            expected.append({"ok": True, "revision": revision, "hits": hits})
    report = cli_case(directory, "mixed", {
        "regions": collection([feature(i, box) for i, box in initial.items()]),
        "operations": operations,
    }, 1)
    assert report["ok"] and report["invariant_errors"] == []
    assert report["revision"] == revision
    for i, (want, got) in enumerate(zip(expected, report["results"], strict=True)):
        assert all(got.get(k) == v for k, v in want.items()), (i, want, got)
        if not want["ok"]:
            error_result(got)
            if "failed_change" not in want:
                assert "revision conflict" in got["message"] and "failed_change" not in got
    summary = {"batches": 100, "committed": commits, "rejected": 100 - commits,
               "queries": 2400, "final_revision": revision, "seed": 20261211}
    write_json(directory / "summary.json", summary)
    print("Atomic edits CLI checks passed", json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
