"""Check owned application interfaces without opening generated files."""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import sys

if __package__:
    from .contract_audit import API, STAMP, Findings, bindings, clients, evolution, rust, sources
    from .owned_files import atomic_record
else:
    from contract_audit import API, STAMP, Findings, bindings, clients, evolution, rust, sources
    from owned_files import atomic_record


ROOT = Path(__file__).resolve().parents[1]
CHECKS = ("verify", "coverage", "diff")
OPERATIONS = CHECKS + ("stamp",)
_INPUT_ERRORS = (OSError, ValueError, RecursionError, subprocess.SubprocessError)


def _result(operation, findings, *, status=None, matrix=None, freshness=None, inputs=None):
    ok = not findings.counts["errors"]
    data = {"version": 1, "operation": operation, "ok": ok,
            "status": status or ("ok" if ok else "failed"),
            "counts": dict(findings.counts), "matrix": matrix or [],
            "freshness": freshness or {"status": "unchecked"},
            "issues": findings.issues, "changes": findings.changes}
    if inputs:
        data["metadata"] = inputs
    return data


def _invalid(operation):
    findings = Findings()
    findings.issue("input", API, "Check the project sources, command options and requested Git revision.")
    return _result(operation if operation in OPERATIONS else "verify", findings, status="invalid")


def metadata(root: Path):
    """Fingerprint current generator inputs. Does not read the generated artifacts."""
    body = report(root, "stamp")
    if body["ok"] and "metadata" in body:
        return body["metadata"]
    raise ValueError("Unable to determine generator inputs")


def report(root: Path, operation="verify", base=None, *, require_stamp=False):
    """Return one versioned report. The architecture checker can skip unrelated fixtures."""
    try:
        if operation not in OPERATIONS or operation == "stamp" and base is not None:
            return _invalid(operation)
        findings = Findings()
        files = sources.current(root, callers=operation != "stamp")
        if API not in files:
            return _result(operation, findings, status="notApplicable")
        if not files[API].strip():
            return _invalid(operation)
        api = rust.functions(files[API], findings)
        models = rust.models(files, api, findings)
        inputs = bindings.stamp(files, api, models)
        if operation == "stamp":
            bindings.generator(files, (), models, findings)
            return _result(operation, findings, inputs=inputs)
        matrix = clients.coverage(files, api, models, findings)
        freshness = bindings.freshness(files, inputs, findings, require_stamp)
        if base is not None or operation == "diff":
            previous = sources.historical(root, base if base is not None else "HEAD")
            evolution.compare(previous, files, api, models, findings)
        return _result(operation, findings, matrix=matrix, freshness=freshness)
    except _INPUT_ERRORS:
        return _invalid(operation)


def _write(root, inputs):
    # A missing stamp can be created only in the existing tooling directory.
    # Do not replace malformed or unrelated data, even at this reserved name.
    existing = sources.read_files(root, [STAMP])
    if STAMP in existing:
        value = json.loads(existing[STAMP])
        if not isinstance(value, dict) or value.get("owner") != "nextreader.contracts" or value.get("version") != 1:
            raise ValueError("Unrecognized metadata")
        if value == inputs:
            return
    atomic_record(root / STAMP, inputs)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError("Invalid options")


def _print(body):
    if body["operation"] == "stamp" and "metadata" in body:
        print(json.dumps(body["metadata"], sort_keys=True))
    elif body["operation"] == "coverage":
        keys = ("feature", "rust", "flutter", "http", "cli", "tests")
        print("\t".join(keys))
        for row in body["matrix"]:
            print("\t".join(str(row[k]) for k in keys))
    for change in body["changes"]:
        print(change["kind"], change["name"])
    for item in body["issues"]:
        print(item["severity"], item["code"], item["path"], item["line"], item["message"])
    counts = body["counts"]
    print(f'{counts["errors"]} errors, {counts["warnings"]} warnings, {counts["changes"]} interface changes')


_CATEGORIES = {
    "generation": {"missingStamp", "staleStamp", "versionSkew", "bridgeConfig", "generatorManifest",
                   "duplicateSource", "modelSource"},
    "dispatch": {"duplicateRoute", "dispatchKeys", "privateRoute", "missingRoute", "missingDispatch",
                 "terminalRoute", "terminalWildcard"},
    "clients": {"errorMapping", "missingAdapter", "adapterName", "duplicateAdapter", "method", "response",
                "parameters", "requestKeys"},
    "compatibility": {"breaking", "unknownVariant", "strictReader", "enumOrder", "baseUnsupported"},
}


def _checkout_summary(body):
    """The CLI receives fixed labels and totals. No names, paths, refs, messages or digests."""
    status, counts = body["status"], body["counts"]
    summary = {"schemaVersion": 1, "command": "contracts", "operation": body["operation"], "status": status}
    if status == "invalid" or not counts.get("rust"):
        return dict(summary, status="invalid")
    if not counts.get("flutter") or not counts.get("webAdapters"):
        return dict(summary, status="unavailable", reason="missingFlutter")
    categories = Counter()
    for item in body["issues"]:
        code = item["code"].removeprefix("contracts.")
        group = next((name for name, members in _CATEGORIES.items() if code in members), "declarations")
        categories[group] += 1
    changes = Counter("breaking" if item["breaking"] else "added" for item in body["changes"])
    for values, total in ((categories, counts["errors"] + counts["warnings"]), (changes, counts["changes"])):
        if sum(values.values()) < total:
            values["omitted"] = total - sum(values.values())
    return dict(summary, counts=counts, findings=dict(categories), changeKinds=dict(changes),
                freshness=body["freshness"]["status"],
                matrix=body["matrix"] if body["operation"] == "coverage" else [])


def main(argv=None, *, root=ROOT, checkout=False):
    raw = sys.argv[1:] if argv is None else argv
    parser = Parser(description=__doc__, allow_abbrev=False)
    parser.add_argument("operation", choices=CHECKS if checkout else OPERATIONS)
    parser.add_argument("--base", help="Compare the working tree with this Git revision.")
    parser.add_argument("--json", action="store_true", help="Print one machine-readable report.")
    if checkout:
        parser.set_defaults(write=False, require_stamp=False)
    else:
        parser.add_argument("--require-stamp", action="store_true", help="Fail when generation metadata is absent.")
        parser.add_argument("--write", action="store_true", help="Record a stamp only after successful regeneration.")
    try:
        args = parser.parse_args(raw)
        if checkout and args.base is not None and (args.operation != "diff"
                                                   or args.base in {"0" * 40, "0" * 64}):
            raise ValueError("Only diff accepts an existing comparison base")
        if args.write and args.operation != "stamp":
            raise ValueError("Writing requires stamp")
        body = report(root, args.operation, args.base, require_stamp=args.require_stamp)
        if body["status"] == "notApplicable":
            body = _invalid(args.operation)
        if args.write and body["ok"]:
            _write(root, body["metadata"])
    except _INPUT_ERRORS:
        body = _invalid(raw[0] if raw else "verify")
    if checkout:
        summary = _checkout_summary(body)
        if "--json" in raw:
            print(json.dumps(summary, separators=(",", ":"), sort_keys=True))
        elif "counts" in summary:
            _print(dict(summary, issues=[], changes=[]))
        else:
            print(summary.get("reason", summary["status"]))
        return {"ok": 0, "failed": 1, "invalid": 2, "unavailable": 7}[summary["status"]]
    if "--json" in raw:
        print(json.dumps(body, separators=(",", ":"), sort_keys=True))
    else:
        _print(body)
    if body["status"] == "invalid":
        return 2
    return 0 if body["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
