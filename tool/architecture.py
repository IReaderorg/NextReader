"""Inspect NextReader dependency boundaries and new architectural regressions."""
import argparse
from collections import defaultdict, deque, Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from architecture_dart import findings  # Existing callers inspect a single Dart source.
from architecture_graph import analyze, changes
from architecture_history import MissingBase, allowed, relative, snapshots
from architecture_rules import Issue
from build_metrics import MeasurementError, artifact_size
from contract_audit import API


COMMANDS = ("check", "report", "dependencies")
MAX_FINDINGS = 200


def contract_issues(root, base, contracts):
    if contracts is None:
        from contracts import report as verify
        result = verify(root, "verify", base=base, require_stamp=True)
    else:
        result = contracts(root, "verify", base=base)
    if result["version"] != 1 or result.get("status") in {"invalid", "notApplicable"}:
        raise ValueError("contracts.version")
    remaining = {"error": result["counts"]["errors"], "review": result["counts"]["warnings"]}
    for item in result["issues"]:
        path = item["path"]
        rule = item["code"]
        if not re.fullmatch(r"[a-zA-Z0-9._-]{1,80}", rule):
            rule = "contract.invalid"
        severity = "review" if item["severity"] == "warning" else "error"
        remaining[severity] -= 1
        yield Issue(path if relative(path) else API, max(1, int(item["line"])), rule,
                    "contract", severity)
    for severity, omitted in remaining.items():
        if omitted > 0:
            yield Issue(API, 1, "contract.omitted", "contract", severity, omitted)
    if not result["ok"] and not result["counts"]["errors"]:
        yield Issue(API, 1, "contract.invalid", "contract")


def classify(root, base, contracts):
    before, after, renamed, tree = snapshots(root, base)
    previous = defaultdict(deque)
    for problem in sorted(analyze(before)[0]):
        path = renamed.get(problem.path, problem.path)
        previous[path, problem.rule, problem.key].append(problem)

    # Count occurrences, not line numbers. Reformatting and Git renames
    # preserve inherited findings. A second identical copy is still new.
    current, dependencies = analyze(after)
    rows = []
    for problem in sorted(current):
        inherited = previous[problem.path, problem.rule, problem.key]
        rows.append(("existing" if inherited else "new", problem))
        if inherited:
            inherited.popleft()
    for queue in previous.values():
        rows.extend(("resolved", item) for item in queue)
    rows.extend(("new", item) for item in changes(before, after))
    if API in after or contracts is not None:
        rows.extend(("new", item) for item in contract_issues(root, tree, contracts))
    elif API in before:
        rows.append(("new", Issue(API, 1, "contracts.apiMissing", "contract")))
    return rows, dependencies


def report(root, operation="check", base="HEAD", *, artifact=None, max_bytes=None, contracts=None):
    if operation not in COMMANDS:
        raise ValueError("architecture.command")
    binary = None
    if artifact is not None or max_bytes is not None:
        if artifact is None or max_bytes is None or max_bytes < 1:
            raise ValueError("binary.input")
        binary = {**artifact_size(Path(artifact), False), "maxBytes": max_bytes}
    rows, dependencies = classify(root, base, contracts)
    if binary and binary["bytes"] > max_bytes:
        rows.append(("new", Issue("artifact", 1, "binary.limit", "size")))
    counts = Counter(new=0, existing=0, resolved=0, blocking=0)
    rules = defaultdict(lambda: Counter(new=0, existing=0, resolved=0, blocking=0))
    for status, issue in rows:
        for target in (counts, rules[issue.rule]):
            target[status] += issue.count
            if status == "new" and issue.severity == "error":
                target["blocking"] += issue.count
    if operation == "check":
        rows = [row for row in rows if row[0] == "new"]
    rows.sort(key=lambda row: (row[0] != "new", row[1].severity != "error",
                               row[0], row[1].path, row[1].line, row[1].rule))
    result = {
        "version": 1, "operation": operation, "ok": counts["blocking"] == 0,
        "summary": dict(counts),
        "rules": [{"rule": name, **rules[name]} for name in sorted(rules)[:64]],
        "findings": [{"path": item.path, "line": item.line, "severity": item.severity,
                      "rule": item.rule, "status": status, "count": item.count}
                     for status, item in rows[:MAX_FINDINGS]],
        "truncated": len(rows) > MAX_FINDINGS or len(rules) > 64
                     or any(item.rule == "contract.omitted" for _, item in rows),
    }
    if operation != "check":
        result["dependencies"] = dependencies
        result["truncated"] |= dependencies["truncated"]
    if binary:
        result["binary"] = binary
    return result


def check(root, base):
    """Existing Python callers receive all new errors, even beyond the report cap."""
    rows, _ = classify(root, base, None)
    return [f"{issue.path}:{issue.line}: {issue.rule}" for status, issue in rows
            if status == "new" and issue.severity == "error"]


def human(data):
    if "error" in data:
        print(data["error"])
        return
    for row in data["findings"]:
        print("{path}:{line}: {status} {severity} {rule}".format(**row))
    if data["operation"] == "report":
        for row in data["rules"]:
            print("{rule}: {new} new, {existing} existing, {resolved} resolved".format(**row))
    if data["operation"] == "dependencies":
        for edge in data["dependencies"]["edges"]:
            print("{kind} {source} -> {target} ({count})".format(**edge))
    if data["truncated"]:
        print("Showing the first entries. Totals include all findings.")
    if data["operation"] == "check" and not data["summary"]["new"]:
        print("No new UI text or dependency violations.")
    else:
        print("{blocking} blocking, {new} new, {existing} existing, {resolved} resolved"
              .format(**data["summary"]))


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError("architecture.input")


def checkout_result(data):
    """Expose counts and known workspace names. Detailed findings stay local."""
    result = {"schemaVersion": 1, "command": "architecture", "operation": data["operation"]}
    if "error" in data:
        return {**result, "status": "invalid"}
    summary = data["summary"]
    rules = defaultdict(Counter)
    remainder = Counter(summary)
    for row in data["rules"]:
        key = row["rule"]
        if key.startswith(("contract.", "contracts.")):
            key = "contracts"
        counts = {field: row[field] for field in summary}
        rules[key].update(counts)
        remainder.subtract(counts)
    if any(remainder.values()):
        rules["other"] = remainder
    result.update(status="ok" if data["ok"] else "failed", summary=summary, rules=rules)
    if "dependencies" in data:
        result["dependencies"] = {key: data["dependencies"][key] for key in (
            "cargoEdges", "pubEdges", "featureEdges", "featureImports", "edgeCount",
            "cargoCycles", "dartCycles", "cycleCount", "workspace",
        )}
    return result


def main(argv=None, *, root=None, checkout=False):
    argv = sys.argv[1:] if argv is None else argv
    parser = Parser(description=__doc__, allow_abbrev=False)
    parser.add_argument("operation", nargs="?", choices=COMMANDS, default="check")
    parser.add_argument("--base", default="HEAD")
    parser.add_argument("--json", action="store_true")
    if checkout:
        parser.set_defaults(artifact=None, max_bytes=None)
    else:
        parser.add_argument("--artifact", type=Path)
        parser.add_argument("--max-bytes", type=int)
    operation, code = "check", 2
    try:
        args = parser.parse_args(argv)
        operation = args.operation
        if checkout and args.base in {"0" * 40, "0" * 64}:
            raise MissingBase
        root = root or Path(__file__).resolve().parents[1]
        data = report(root, operation, args.base, artifact=args.artifact, max_bytes=args.max_bytes)
        code = int(operation == "check" and not data["ok"])
    except MissingBase:
        data = {"error": "architecture.base"}
    except (ValueError, MeasurementError, OSError, subprocess.SubprocessError,
            ImportError, KeyError, TypeError, RecursionError):
        data = {"error": "architecture.input"}
    if code == 2:
        data.update(version=1, operation=operation, ok=False)
    if checkout or "--json" in argv:
        body = checkout_result(data) if checkout else data
        print(json.dumps(body, sort_keys=True, separators=(",", ":")))
    else:
        human(data)
    return code


if __name__ == "__main__":
    raise SystemExit(main())
