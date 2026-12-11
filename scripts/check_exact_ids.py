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
    write_json(directory / "summary.json", summary)
    print("Exact Int32 CLI checks passed", json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
