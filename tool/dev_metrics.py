"""Report bounded observations from the local verification ledger."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys

from verification import VerificationError, ledger


ROOT = Path(__file__).resolve().parents[1]
BUILDS = {"rust.fixture", "server.build", "web.build", "android.build", "windows.package"}
TESTS = {"android.unit", "native.android", "native.windows", "web.lan",
         "tooling.verification", "tooling.architecture", "contracts.models", "contracts.audit",
         "performance.regression"}
OUTCOMES = ("passed", "failed", "reused", "blocked", "unavailable")
LIMITATIONS = [
    "Each duration covers a whole command. Tests can include compilation.",
    "Only explicit result reuse is visible. Compiler and SDK cache hits are unknown.",
    "Ready waits can include resource contention and scheduler delay. Exact lock time is unknown.",
    "Repeated passes, retries and mixed outcomes are observations on equivalent inputs. "
    "They cannot establish redundant work or a flaky test.",
]


def _selected(operation, key):
    if operation == "builds":
        return key in BUILDS
    if operation == "tests":
        return key in TESTS or key.endswith(".test")
    return True


def _ran(row):
    return row["status"] in ("failed", "passed") and not row.get("reused")


def _timings(samples):
    ordered = sorted(samples)
    n = len(ordered)
    return {
        "count": n, "totalMs": sum(ordered) if n else None,
        "p50Ms": ordered[(n - 1) // 2] if n else None,
        "p95Ms": ordered[(95 * n - 1) // 100] if n else None,
    }


def _idle(plan):
    """Estimate wall time outside the union of measured check intervals."""
    intervals = []
    end = plan["elapsedMs"]
    for row in plan["results"]:
        if _ran(row):
            start = row.get("startedMs")
            if start is None or start > end or start + row["elapsedMs"] > end + 1:
                return None
            intervals.append((start, min(end, start + row["elapsedMs"])))
    if not intervals:
        return None
    covered = cursor = 0
    for start, finish in sorted(intervals):
        covered += max(0, finish - max(cursor, start))
        cursor = max(cursor, finish)
    return end - covered


def _wall(record):
    return sum(plan["elapsedMs"] for plan in record["plans"])


def _describe(record):
    evidence = record["evidence"]
    idle = [_idle(p) for p in record["plans"]]
    return {
        "idleMs": sum(idle) if None not in idle else None,
        "checkMs": sum(r["elapsedMs"] for p in record["plans"] for r in p["results"] if _ran(r)),
        "runId": record["runId"], "command": record["command"], "status": record["status"],
        "recordedAtMs": record["recordedAtMs"], "wallMs": _wall(record),
        "levels": [plan["level"] for plan in record["plans"]],
        "jobs": [plan["capacity"]["jobs"] for plan in record["plans"]],
        "unchanged": evidence["unchanged"], "clean": evidence["clean"],
    }


def _scope(record):
    """Requested concurrency may differ when comparing serial and parallel runs."""
    return tuple((p["level"], p["recipeDigest"], p["capacity"]["threads"],
                  tuple(row["id"] for row in p["results"])) for p in record["plans"])


def _repetition(records, operation):
    # Compare only the same check, command, full recipe, inputs and concurrency.
    # A previous failure followed by another run is at most evidence of a retry.
    previous = {}
    observed = defaultdict(set)
    totals = {"afterFailure": 0, "recovered": 0, "repeatPasses": 0}
    for record in reversed(records):
        data = record["evidence"]
        if not data["unchanged"]:
            continue
        stamp = (record["command"], data["revision"], data["inputDigest"], data["clean"],
                 data["environmentDigest"], _scope(record))
        finish = record["recordedAtMs"]
        start = finish - _wall(record)
        for index, plan in enumerate(record["plans"]):
            for row in plan["results"]:
                if not _ran(row) or row["id"] == "native.android" or not _selected(operation, row["id"]):
                    continue
                key = (stamp, index, plan["capacity"]["jobs"], row["id"])
                status = row["status"]
                observed[key].add(status)
                prior = previous.get(key)
                if prior and prior[0] < start:
                    if prior[1] == "failed":
                        totals["afterFailure"] += 1
                        totals["recovered"] += int(status == "passed")
                    elif status == "passed":
                        totals["repeatPasses"] += 1
                previous[key] = (finish, status)
    mixed = Counter(key[-1] for key, states in observed.items() if len(states) > 1)
    return {**totals, "mixedOutcomeGroups": sum(mixed.values())}, mixed


def _summary(records, operation):
    grouped = defaultdict(list)
    outcomes = dict.fromkeys(OUTCOMES, 0)
    for record in records:
        for plan in record["plans"]:
            for row in plan["results"]:
                if _selected(operation, row["id"]):
                    grouped[row["id"]].append(row)
                    outcomes["reused" if row.get("reused") else row["status"]] += 1

    report = {
        "status": "ok" if grouped else "unavailable",
        "runs": [_describe(record) for record in records],
        "changedRuns": sum(not r["evidence"]["unchanged"] for r in records),
        "limitations": list(LIMITATIONS),
    }
    if not grouped:
        report["reason"] = "noMatchingChecks" if records else "noHistory"
        return report

    repeat, mixed = _repetition(records, operation)
    durations, waits, contention, contributors = [], [], [], []
    for key, rows in grouped.items():
        executed = [row for row in rows if _ran(row)]
        times = [r["elapsedMs"] for r in executed]
        ready = [r["waitMs"] for r in executed if "waitMs" in r]
        attempts = [r["contended"] for r in executed if "contended" in r]
        durations.extend(times)
        waits.extend(ready)
        contention.extend(attempts)
        contributors.append({
            "id": key, **_timings(times), "readyWaitMs": sum(ready) if ready else None,
            "contended": sum(attempts) if attempts else None,
            "failed": sum(r["status"] == "failed" for r in executed),
            "mixedOutcomeGroups": mixed[key],
        })
    contributors.sort(key=lambda c: (-(c["totalMs"] or 0), c["id"]))
    longest = sorted((c for c in contributors if c["readyWaitMs"]),
                     key=lambda c: (-c["readyWaitMs"], c["id"]))
    decisions = outcomes["passed"] + outcomes["failed"] + outcomes["reused"]
    report.update(
        execution=_timings(durations), readyWait=_timings(waits), outcomes=outcomes,
        contendedChecks=sum(contention) if contention else None, contentionSamples=len(contention),
        reusePercent=round(100 * outcomes["reused"] / decisions, 2) if decisions else None,
        repetition=repeat, contributors=contributors[:10], longestWaits=longest[:5],
    )
    if operation == "bottlenecks":
        levels = defaultdict(list)
        for record in records:
            for plan in record["plans"]:
                if plan["results"]:
                    levels[plan["level"]].append(plan["elapsedMs"])
        idle = (_idle(plan) for record in records for plan in record["plans"])
        report.update(
            verification=_timings(_wall(r) for r in records if r["status"] != "no_changes"),
            plansByLevel={level: _timings(times) for level, times in levels.items()},
            estimatedIdle=_timings(ms for ms in idle if ms is not None),
        )
        report["limitations"].append(
            "Wall time sums plans. Estimated idle includes scheduling gaps, excludes missing "
            "timelines and does not measure developer activity."
        )
    return report


def _compare(before, after):
    left, right = before["evidence"], after["evidence"]
    reasons = []
    if not left["unchanged"] or not right["unchanged"]:
        reasons.append("changedInputs")
    if any(left[k] != right[k] for k in ("revision", "inputDigest", "clean")):
        reasons.append("differentInputs")
    if left["environmentDigest"] != right["environmentDigest"]:
        reasons.append("differentEnvironment")
    if before["command"] != after["command"] or _scope(before) != _scope(after):
        reasons.append("differentChecks")
    for record in (before, after):
        rows = [r for p in record["plans"] for r in p["results"]]
        if (record["status"] != "passed" or not rows
                or any(r["status"] != "passed" or r.get("exitCode", 0) != 0 for r in rows)):
            reasons.append("incomplete")
        if any(r["id"] == "native.android" for r in rows):
            # The recipe intentionally omits the physical device identifier.
            reasons.append("unknownDevice")
        if any(r.get("reused") for r in rows):
            reasons.append("reused")
        if any(p["elapsedMs"] <= 0 or not p["results"] for p in record["plans"]):
            reasons.append("missingTiming")
    if reasons:
        return {"status": "incompatible", "reasons": sorted(set(reasons))}
    old, new = _wall(before), _wall(after)
    clean = left["clean"] and bool(left["revision"].strip("0"))
    changes = []
    for first, second in zip(before["plans"], after["plans"], strict=True):
        for a, b in zip(first["results"], second["results"], strict=True):
            changes.append({
                "id": a["id"], "level": first["level"],
                "beforeMs": a["elapsedMs"], "afterMs": b["elapsedMs"],
                "deltaMs": b["elapsedMs"] - a["elapsedMs"],
            })
    changes.sort(key=lambda c: (-abs(c["deltaMs"]), c["id"]))
    return {
        "status": "ok", "before": _describe(before), "after": _describe(after),
        "evidenceScope": "clean" if clean else "local-uncommitted",
        "eligibleForPublication": clean, "contributors": changes[:10],
        "deltaMs": new - old, "changePercent": round(100 * (new - old) / old, 2),
        "speedup": round(old / new, 3),
        "limitations": [
            "One pair of plan durations is an observation. Compiler cache state, system load "
            "and physical device identity are outside these receipts."
        ],
    }


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError


def _args(argv):
    parser = _Parser(prog="dev metrics", allow_abbrev=False)
    parser.add_argument("operation", choices=("builds", "tests", "bottlenecks", "compare"))
    parser.add_argument("--limit", type=int, help="Most recent receipts, 1 to 64")
    parser.add_argument("--before", help="First run ID for comparison")
    parser.add_argument("--after", help="Second run ID for comparison")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if args.operation == "compare":
        if (args.limit is not None or args.before == args.after
                or not all(re.fullmatch(r"[a-f0-9]{32}", key or "") for key in (args.before, args.after))):
            raise ValueError
    elif (args.before is not None or args.after is not None
          or args.limit is not None and not 1 <= args.limit <= ledger.LIMIT):
        raise ValueError
    return args


def _ms(value):
    return "unmeasured" if value is None else f"{value} ms"


def _show(report):
    print("Developer metrics", report.get("operation", ""), report["status"])
    if report["status"] != "ok":
        messages = {
            "noMatchingChecks": "No matching checks in recent receipts. Try a larger --limit.",
            "noHistory": "No readable verification history. Run a verification plan first.",
            "missingRun": "A selected run is unavailable. Use bottlenecks --limit 64 to list runs.",
            "invalidArgumentsOrHistory": "Check the arguments with --help and verify ledger access.",
        }
        print(messages[report["reason"]] if "reason" in report else ", ".join(report["reasons"]))
        return
    if report["operation"] == "compare":
        print(f'{report["before"]["wallMs"]} ms to {report["after"]["wallMs"]} ms, '
              f'{report["changePercent"]:+.2f}%, {report["speedup"]}x ({report["evidenceScope"]})')
        for row in report["contributors"]:
            print(row["level"], row["id"], f'{row["deltaMs"]:+} ms')
    else:
        ran, outcomes = report["execution"], report["outcomes"]
        print(f'{ran["count"]} executions, {_ms(ran["totalMs"])} in checks, '
              f'p50 {_ms(ran["p50Ms"])}, p95 {_ms(ran["p95Ms"])}')
        print(", ".join(f"{count} {key}" for key, count in outcomes.items()))
        contention = report["contendedChecks"]
        print("Ready wait", _ms(report["readyWait"]["totalMs"]),
              "with", "unknown" if contention is None else contention, "contended checks")
        if "verification" in report:
            print("Total plan time", _ms(report["verification"]["totalMs"]),
                  "and estimated idle", _ms(report["estimatedIdle"]["totalMs"]))
            for level, times in report["plansByLevel"].items():
                print(level, times["count"], "plans, p50", _ms(times["p50Ms"]), "p95", _ms(times["p95Ms"]))
        repeat = report["repetition"]
        print(f'{repeat["repeatPasses"]} repeat passes, {repeat["afterFailure"]} repeats after '
              f'failure, {repeat["recovered"]} recovered, {repeat["mixedOutcomeGroups"]} mixed outcomes')
        for row in report["contributors"]:
            print(row["id"], row["count"], "executions", _ms(row["totalMs"]),
                  "with ready wait", _ms(row["readyWaitMs"]))
        for record in report["runs"]:
            state = "clean" if record["clean"] else "local"
            print(record["runId"], record["status"], _ms(record["wallMs"]),
                  state if record["unchanged"] else "changed")
    for note in report["limitations"]:
        print(note)


def main(argv=None, *, reader=ledger.read):
    argv = sys.argv[1:] if argv is None else argv
    report = {"schemaVersion": 1, "command": "metrics", "status": "error"}
    code = 2
    try:
        args = _args(argv)
        report["operation"] = args.operation
        records = reader(ROOT)
        if args.operation == "compare":
            by_id = {r["runId"]: r for r in records}
            if args.before not in by_id or args.after not in by_id:
                report.update(status="unavailable", reason="missingRun")
            else:
                report.update(_compare(by_id[args.before], by_id[args.after]))
            code = int(report["status"] != "ok")
        else:
            report.update(_summary(records[:args.limit or 16], args.operation))
            code = 0
    except (OSError, VerificationError, ValueError):
        report["reason"] = "invalidArgumentsOrHistory"
    if "--json" in argv:
        print(json.dumps(report, sort_keys=True))
    else:
        _show(report)
    return code


if __name__ == "__main__":
    raise SystemExit(main())
