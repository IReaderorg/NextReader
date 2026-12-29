"""Command-line entrypoint. Plans contain project-defined IDs and relative paths."""
import argparse
import json
import os
from pathlib import Path
import re
import sys
import time

from . import VerificationError, ledger
from .changes import discover
from .evidence import capture, recipe
from .plan import build_plan
from .run import execute
from .resources import Budget, groups
from .scopes import ALIASES, FEATURES


ROOT = Path(__file__).resolve().parents[2]
SUITES = ("rust", "flutter", "web", "native", "integration")
LEVELS = ("fast", "feature", "milestone", "release")


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        # argparse embeds invalid arguments in its diagnostics.
        raise VerificationError("Invalid verification arguments. Use --help for supported scopes.")


def parse(argv):
    parser = _Parser(prog="dev", allow_abbrev=False,
                     description="Plan and execute the relevant Omnira checks.")
    parser.add_argument("command", choices=("verify", "test"))
    parser.add_argument("--changed", action="store_true", help="Include tracked and untracked changes")
    parser.add_argument("--base", metavar="REV", help="Compare against a Git revision (implies --changed)")
    parser.add_argument("--feature", action="append", default=[], type=str.lower,
                        choices=sorted(FEATURES.keys() | ALIASES.keys()))
    parser.add_argument("--level", choices=LEVELS, type=str.lower)
    parser.add_argument("--full", action="store_true", help="Run the complete milestone checks")
    parser.add_argument("--reuse", action="store_true",
                        help="Reuse matching focused deterministic tooling checks in a clean checkout")
    parser.add_argument("--jobs", type=int, choices=(1, 2, 3),
                        help="Maximum simultaneous checks. Use 1 for serial execution.")
    for suite in SUITES:
        parser.add_argument("--" + suite, action="store_true")
    parser.add_argument("--compare-full", action="store_true",
                        help="Also run the full plan and flag broader-only failures")
    parser.add_argument("--device", help="Windows or an explicitly selected Android device")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--progress", action="store_true",
                        help="Show stage names, status and elapsed time on stderr")
    args = parser.parse_args(argv)
    args.feature = sorted({ALIASES.get(item, item) for item in args.feature})
    args.suites = {key for key in SUITES if getattr(args, key)}
    args.changed |= args.base is not None
    if args.full and args.level in ("fast", "feature"):
        raise VerificationError("Choose --full or a focused verification level.")
    args.level = args.level or ("milestone" if args.full else "feature" if args.feature else "fast")
    if args.level in ("milestone", "release"):
        if args.reuse:
            raise VerificationError("Milestone and release checks always run afresh.")
        if args.suites or args.compare_full:
            raise VerificationError("Milestone and release checks cannot be narrowed to selected suites.")
    elif not (args.suites or args.changed or args.feature):
        if args.command == "test" and not args.compare_full:
            args.suites.add("flutter")
            args.flutter = True
        else:
            args.changed = True
    if args.device is not None:
        if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._:-]{0,127}", args.device):
            raise VerificationError("Use a supported device identifier.")
        if not (args.native or args.integration or args.compare_full or
                args.level in ("milestone", "release")):
            raise VerificationError("Select native or integration checks before choosing a device.")
    return args


def _show(report):
    if report["status"] == "error":
        print(report["message"], file=sys.stderr)
        return
    for plan in report["plans"]:
        print(f'{plan["level"].capitalize()} verification')
        if "capacity" in plan:
            print(f'  {plan["capacity"]["jobs"]} concurrent checks allowed, {plan["elapsedMs"]} ms elapsed')
        for reason in plan["reasons"]:
            print("  " + reason)
        for check in plan["checks"]:
            command = " ".join(check["argv"])
            print(f'  {check["id"]} [{check["cwd"]}] {command}')
            if check.get("unavailable"):
                print("    " + check["unavailable"])
        for result in plan.get("results", []):
            source = "reused" if result.get("reused") else result["status"]
            print(f'  {result["id"]} {source} ({result["elapsedMs"]} ms)')
            if result.get("hint"):
                print("    " + result["hint"])
    if "comparison" in report:
        print("Comparison " + report["comparison"]["status"])
        for key in report["comparison"]["possibleOmissions"]:
            print("  Review broader failure " + key)
    if "hint" in report:
        print(report["hint"])
    if "runId" in report:
        print("Local verification receipt " + (report["runId"] or "unavailable"))
    print("Verification " + report["status"])


def _progress(key, status, elapsed, *, replay=None):
    # Build labels from the fixed resource policy. Unknown commands run alone.
    if "exclusive" in groups(key) and key != "performance.regression":
        key = "check"
    try:
        print(f"{key} {status} {elapsed}ms", file=sys.stderr, flush=True)
        if replay:
            print(replay, file=sys.stderr, flush=True)
    except (OSError, ValueError):
        pass  # A closed progress stream never invalidates a verification run.


def report_for(root: Path, args):
    """Run only the project-defined plan against an explicitly selected root."""
    snapshot = None if args.dry_run else capture(root)
    base = args.base if args.base is not None else "HEAD"
    changes = discover(root, base, snapshot=snapshot) if args.changed else None
    paths = changes.paths if changes else ()
    base = changes.base if changes else "HEAD"
    plans = [build_plan(root, args, paths, base=base, windows=os.name == "nt")]
    if args.compare_full:
        plans.append(build_plan(root, args, paths, base=base, windows=os.name == "nt",
                                level="milestone"))
    report = {
        "schemaVersion": 1, "command": args.command,
        "status": "planned" if args.dry_run else "passed",
        "changes": changes.counts if changes else {}, "plans": [],
    }
    for plan in plans:
        part = plan.describe()
        part["recipeDigest"] = recipe(plan.steps)
        part["requestedJobs"] = args.jobs
        part["reuseRequested"] = args.reuse and plan.level in ("fast", "feature")
        report["plans"].append(part)
        if not args.dry_run:
            progress = None if args.json or args.progress else lambda key: print(f"Running {key}", flush=True)
            part["capacity"] = Budget.measure(root).describe(args.jobs)
            started = time.monotonic()
            reuse = (ledger.reusable(root, snapshot, args.command, plan.level, part["recipeDigest"],
                                     tuple(step.key for step in plan.steps))
                     if part["reuseRequested"] else set())
            # Always execute the complete milestone, including when a focused
            # plan with overlapping checks has just finished.
            part["results"] = execute(plan.steps, root, progress=progress, reuse=reuse,
                                      events=_progress if args.progress else None,
                                      jobs=part["capacity"]["jobs"])
            part["elapsedMs"] = round((time.monotonic() - started) * 1000)
            if any(row["status"] != "passed" for row in part["results"]):
                report["status"] = "failed"
    if not args.dry_run and not any(p.steps for p in plans):
        report["status"] = "no_changes"
    if snapshot is not None:
        report["evidence"] = snapshot.report(capture(root))
        if not report["evidence"]["unchanged"]:
            report["status"] = "failed"
            report["hint"] = "Inputs changed during verification. Rerun against the integrated revision."
    if args.compare_full:
        focused, broad = report["plans"]
        missing = [step.key for step in plans[1].steps if step not in plans[0].steps]
        narrow_failed = any(row["status"] != "passed" for row in focused.get("results", []))
        failures = [r["id"] for r in broad.get("results", [])
                    if r["id"] in missing and r["status"] == "failed" and r.get("exitCode")]
        report["comparison"] = {
            "status": ("planned" if args.dry_run else "focused_failed" if narrow_failed
                       else "broader_failed" if failures else "incomplete"
                       if report["status"] == "failed" else "passed"),
            "broaderChecks": missing,
            "possibleOmissions": [] if narrow_failed else failures,
        }
    return report


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    try:
        args = parse(argv)
        if not args.dry_run:
            from build_cache import maintain
            maintain(ROOT)
        report = report_for(ROOT, args)
        if "evidence" in report:
            report["runId"] = ledger.save(ROOT, report)
        status = int(report["status"] == "failed")
    except (ValueError, OSError, KeyboardInterrupt) as error:
        status = 130 if isinstance(error, KeyboardInterrupt) else 2
        message = (str(error) if isinstance(error, VerificationError)
                   else "Verification interrupted." if status == 130
                   else "Cannot read verification inputs. Check repository access.")
        report = {"schemaVersion": 1, "status": "error", "message": message}
    if "--json" in argv:
        print(json.dumps(report, sort_keys=True))
    else:
        _show(report)
    return status
