"""Exercise the file CLI with raw JSON number tokens and a Decimal oracle."""
from __future__ import annotations

from decimal import Decimal
import json
from pathlib import Path

from check_workflow_contract import ROOT, cli_case, collection, error_result, feature, write_json


LEFT = (0, 0, 2, 2)
RIGHT = (8, 0, 10, 2)


def exact_id(token: str) -> int | None:
    # Decimal constructs the exact coefficient even beyond the context precision.
    number = Decimal(token)
    if number.is_zero():
        return 0
    if -2147483648 <= number <= 2147483647 and number == number.to_integral_value():
        return int(number)
    return None


def cases() -> dict[str, int]:
    # Values are existing IDs to protect if a token is invalid. Include aliases
    # due to double rounding, underflow, truncation and out-of-range conversion.
    tokens = {
        "1.0": 1, "1e0": 1, "100e-2": 1, "0.001e+3": 1, "-0.001E3": -1,
        "-0": 0, "-0.0": 0, "0e+999999999": 0, "-0e-999999999": 0,
        "1e+" + "0" * 80 + "0": 1, "0.2147483647e10": 2147483647,
        "21474836470e-1": 2147483647, "-21474836480e-1": -2147483648,
        "0.99999999999999999": 1, "-0.99999999999999999": -1,
        "1.0000000000000001": 1, "100e-3": 0, "1e-400": 0, "-1e-400": 0,
        "1e999999999": 0, "-1e-999999999": 0, "2147483648": -2147483648,
        "-2147483649": 2147483647, "2147483647.0000001": 2147483647,
        "-2147483648.0000001": -2147483648,
    }
    for n in (-2147483648, -101, -1, 0, 1, 101, 2147483647):
        for width in (1, 16, 32, 256):
            zeros = "0" * width
            tokens[f"{n}.{zeros}1"] = n
            if n:
                tokens[f"{n}{zeros}e-{width}"] = n
                tokens[f"{n}{zeros}1e-{width + 1}"] = n
    return tokens


def raw_feature(token: str, box: tuple[int, int, int, int]) -> str:
    shape = feature(0, box)
    shape["id"] = "__raw_number__"
    # Never send a fractional ID through a host float or a JSON round trip.
    return json.dumps(shape).replace('"__raw_number__"', token)


def regions(*items: str) -> str:
    return '{"type":"FeatureCollection","features":[' + ",".join(items) + "]}"


def check_operations(directory: Path) -> dict:
    operations: list[str] = []
    expected: list[tuple[str, dict]] = []
    revision = 0
    tokens = cases()
    accepted = 0

    def edit(op: str, token: str, valid: bool, box=LEFT) -> None:
        nonlocal revision
        payload = '"id":' + token if op == "remove" else '"regions":' + regions(raw_feature(token, box))
        operations.append('{"op":"' + op + '",' + payload + "}")
        if valid:
            revision += 1
        expected.append((f"{op} {token}", {"ok": valid, "revision": revision,
                                           **({"changed": True} if valid else {})}))

    def query(x: int, hits: list[int], token: str) -> None:
        operations.append(json.dumps({"op": "query", "point": [x, 0.5]}))
        expected.append((f"query {x} after {token}", {"ok": True, "revision": revision, "hits": hits}))

    for token, protected in tokens.items():
        identifier = exact_id(token)
        valid = identifier is not None
        if valid:
            accepted += 1
        else:
            # Check insert on an empty index first, so a duplicate error cannot
            # camouflage a fractional ID that was silently rounded.
            edit("insert", token, False)
            query(1, [], token)
            identifier = protected
        edit("insert", token if valid else str(protected), True)
        query(1, [identifier], token)
        edit("replace", token, valid, RIGHT)
        query(1, [] if valid else [identifier], token)
        query(9, [identifier] if valid else [], token)
        edit("remove", token, valid)
        query(9 if valid else 1, [] if valid else [identifier], token)
        if not valid:
            edit("remove", str(protected), True)
            query(1, [], token)

    request = '{"regions":' + json.dumps(collection([])) + ',"operations":[' + ",".join(operations) + "]}"
    report = cli_case(directory, "exact-ids", request, 1)
    assert report["ok"] is True and report["invariant_errors"] == []
    assert report["revision"] == revision, report["revision"]
    for (context, want), actual in zip(expected, report["results"], strict=True):
        assert all(actual.get(k) == v for k, v in want.items()), (context, want, actual)
        if not want["ok"]:
            error_result(actual)
    return {"tokens": len(tokens), "accepted": accepted, "rejected": len(tokens) - accepted,
            "operations": len(operations), "final_revision": revision}


def check_persisted_ids(directory: Path) -> dict:
    """A failed edit must preserve the actual ID set, including after reopening."""
    ids = [-2147483648, 0, 1, 2147483647]
    zeros = "0" * 8192
    raw = {
        "unit": "1" + zeros + "1e-8193",
        "zero": "-7e-8193",
        "lo": "-2147483648." + zeros + "1",
        "hi": "2147483647." + zeros + "1",
        "rev": "4." + zeros + "1",
        "valid": "1" + zeros + "0e-8193",
    }
    # Each malformed decimal maps to a live integer under binary64. Check
    # the spellings independently before testing the CLI with the raw text.
    rounded_ids = {"unit": 1, "zero": 0, "lo": ids[0], "hi": ids[-1], "rev": 4, "valid": 1}
    assert raw.keys() == rounded_ids.keys()
    for key, rounded in rounded_ids.items():
        assert float(raw[key]) == rounded
        assert exact_id(raw[key]) == (1 if key == "valid" else None)

    def encode(body):
        text = json.dumps(body, separators=(",", ":"))
        for key, value in raw.items():
            text = text.replace(json.dumps("$" + key), value)
        return text

    def layer(*keys):
        return collection([feature(key, LEFT) for key in keys])

    def snapshot(*keys):
        return dict(type="MoonGeoSnapshot", format_version=1, revision=4, regions=layer(*keys))

    def remove(key):
        return dict(op="remove", id=key)

    def samples(key):
        return collection([dict(type="Feature", id=key, properties=None,
                                geometry=dict(type="Point", coordinates=[1, 1]))])

    query = dict(op="query", point=[1, 1])
    save = dict(op="checkpoint")
    attempts = [
        remove("$unit"), remove("$lo"), remove("$hi"), remove("$zero"),
        dict(op="batch", expected_revision=4, changes=[remove(0), remove("$unit")]),
        dict(op="preview", expected_revision=4, changes=[remove(1), remove("$zero")], points=[[1, 1]]),
        dict(op="batch", expected_revision="$rev", changes=[remove(1)]),
        dict(op="replace", regions=layer("$unit")),
        dict(op="replace", encoded=dict(id="$lo", wkt="POLYGON ((10 0,12 0,12 2,10 2,10 0))")),
        dict(op="export", ids=["$hi"], format="geojson"),
        dict(op="join", points=samples("$lo")),
        dict(op="join", assignment="priority", priority=["$hi"], points=samples(77)),
        dict(op="restore", expected_revision=4, snapshot=snapshot("$unit")),
        dict(op="merge", expected_revision=4, base=snapshot(*ids), incoming=snapshot("$unit")),
    ]
    operations = [query, save]
    for bad in attempts:
        operations.extend([bad, query])
    operations.append(save)
    request = encode(dict(regions=layer(*ids), operations=operations))
    report = cli_case(directory, "same-point", request, 1)
    assert report["ok"] and report["revision"] == 4 and report["invariant_errors"] == []
    rows = report["results"]
    assert len(rows) == len(operations) and rows[0]["hits"] == ids
    for i, op in enumerate(attempts):
        bad, after = rows[2 + 2 * i:4 + 2 * i]
        error_result(bad)
        assert "integer" in bad["message"] or "fractional" in bad["message"] or "Int32" in bad["message"], bad
        if "changes" in op and len(op["changes"]) == 2:
            assert bad["failed_change"] == 1
        assert bad["revision"] == after["revision"] == 4
        assert after["ok"] and after["hits"] == ids, (i, after)
    assert rows[1]["snapshot"] == rows[-1]["snapshot"]
    # Use a second process and a mathematically exact spelling of 1.
    retry = encode(dict(snapshot=rows[-1]["snapshot"], operations=[query, remove("$valid"), query]))
    reopened = cli_case(directory, "valid-after-reopen", retry, 0)
    before, edit, after = reopened["results"]
    assert before["hits"] == ids and before["revision"] == 4
    assert edit["changed"] and after["hits"] == [ids[0], 0, ids[-1]]
    assert reopened["revision"] == 5 and reopened["invariant_errors"] == []
    for name, source in [("bad-seed", dict(regions=layer("$unit"))),
                         ("bad-snapshot", dict(snapshot=snapshot("$lo")))]:
        failed = cli_case(directory, name, encode(dict(source, operations=[query])), 1)
        error_result(failed)
        assert "results" not in failed
    return dict(rejected_operations=len(attempts), unchanged_queries=1+len(attempts),
                rejected_initial_documents=2, snapshot_preserved=True, reopened_hits=after["hits"])


def main() -> None:
    directory = ROOT / "work/validation/exact-ids"
    directory.mkdir(parents=True, exist_ok=True)
    summary = check_operations(directory)
    invalid = [
        regions(raw_feature("1.0000000000000001", LEFT)),
        regions(raw_feature("-1e-400", LEFT)),
        regions(raw_feature("1", LEFT), raw_feature("100e-2", RIGHT)),
    ]
    for i, source in enumerate(invalid):
        request = '{"regions":' + source + ',"operations":[{"op":"query","point":[1,1]}]}'
        report = cli_case(directory, f"invalid-initial-{i}", request, 1, stdout=True)
        error_result(report)
        assert "results" not in report, report
    summary["rejected_initial_requests"] = len(invalid)
    summary["persisted_ids"] = check_persisted_ids(directory)
    write_json(directory / "summary.json", summary)
    print("Exact Int32 CLI checks passed", json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
