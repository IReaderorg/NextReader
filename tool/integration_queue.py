"""Review pinned task batches and verify disposable combined revisions."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys

import integration_candidate as candidate
from owned_files import Busy, UnsafePath, atomic_record, directory, lease, plain, read_record
from verification import VerificationError, cli
from verification.changes import discover
from verification.evidence import capture, recipe
from verification.plan import build_plan
import workspaces


ROOT = Path(__file__).resolve().parents[1]
OWNER = "nextreader-integration-queue-v1"
ROLES = ("coordinator", "engine", "flutter", "tooling")
LEVELS = ("feature", "milestone", "release")


class QueueError(Exception):
    """The exception value is a private-data-free code."""


def _require(condition, code="invalidManifest"):
    if not condition:
        raise QueueError(code)


def _id(value):
    _require(workspaces._name(value) == value)
    return value


def _read_manifest(name):
    parts = name.replace("\\", "/").split("/")
    _require(len(parts) <= 16 and len(name) <= 240 and name.endswith(".json"), "manifestPath")
    path = ROOT
    for part in parts:
        _require(part == ".local" or bool(re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]*", part))
                 and not part.endswith(".") and not workspaces.RESERVED.fullmatch(part.split(".")[0]),
                 "manifestPath")
        path /= part
        if path != ROOT.joinpath(*parts):
            _require(plain(path, directory=True), "manifestPath")
    _require([p.lower() for p in parts[:2]] != [".local", "queue"], "manifestPath")
    return read_record(path)


def _waves(tasks):
    done = set()
    while len(done) < len(tasks):
        wave = [key for key, task in tasks.items()
                if key not in done and done.issuperset(task["dependsOn"])]
        _require(wave, "dependencyCycle")
        done.update(wave)
        yield wave


def _tasks(manifest):
    _require(isinstance(manifest, dict) and set(manifest) == {"schemaVersion", "id", "base", "tasks"})
    base = manifest["base"]
    _require(type(manifest["schemaVersion"]) is int and manifest["schemaVersion"] == 1
             and candidate.oid(base) and isinstance(manifest["tasks"], list)
             and 1 <= len(manifest["tasks"]) <= workspaces.MAX_WORKERS)
    _id(manifest["id"])
    required = {"id", "feature", "owner", "scopes"}
    allowed = required | {"base", "head", "dependsOn", "workspace"}
    tasks = {}
    for raw in manifest["tasks"]:
        _require(isinstance(raw, dict) and required <= set(raw) <= allowed)
        key = _id(raw["id"])
        _require(key not in tasks and raw["owner"] in ROLES and raw["feature"] in workspaces.FEATURES)
        scopes = raw["scopes"]
        _require(isinstance(scopes, list) and 1 <= len(scopes) <= 32
                 and all(workspaces._scope(path) == path for path in scopes)
                 and len(set(p.lower() for p in scopes)) == len(scopes))
        head = raw.get("head")
        parent = raw.get("base", base)
        _require(candidate.oid(parent, len(base)) and
                 (candidate.oid(head, len(base)) or head is None and "workspace" in raw))
        if "workspace" in raw:
            _id(raw["workspace"])
        needs = raw.get("dependsOn", [])
        _require(isinstance(needs, list) and len(needs) < len(manifest["tasks"])
                 and len({_id(v) for v in needs}) == len(needs))
        tasks[key] = dict(raw, base=parent, head=head, dependsOn=needs, status="ready")
    for row in tasks.values():
        _require(set(row["dependsOn"]) <= tasks.keys(), "dependency")
        _require(row["base"] == base or row["base"] in
                 {tasks[key]["head"] for key in row["dependsOn"]}, "dependencyBase")
    return tasks


def _reservations(tasks, claims):
    state = ROOT / ".local/workspaces"
    if not plain(ROOT / ".local", directory=True) or not plain(state, directory=True):
        return {}
    # Independent workspaces may come and go during a long check.
    return {name: item for name, item in workspaces._registry(state).items()
            if any(name == task.get("workspace") or claims[key] & workspaces._claims(item)
                   or _overlap(task["scopes"], item["scopes"]) for key, task in tasks.items())}


def _claims(scopes):
    return workspaces._claims({"scopes": scopes, "browser": False, "device": False})


def _overlap(first, second):
    return any(workspaces._overlap(a, b) for a in first for b in second)


def _problem(row, issue):
    row.update(status="blocked", issue=issue)


def _inspect(tasks):
    """Check declared and effective ownership, including SQL inside a broader scope."""
    claims = {}
    for key, row in tasks.items():
        scopes = row["scopes"]
        claims[key] = _claims(scopes)
        if not row["head"]:
            row["status"] = "reserved"
        else:
            try:
                paths = candidate.changes(ROOT, row["base"], row["head"])
                if any(not any(path == scope or path.startswith(scope + "/") for scope in scopes)
                       for path in paths):
                    _problem(row, "outOfScope")
                elif any(workspaces._scope(path) != path for path in paths):
                    _problem(row, "unsafePath")
                else:
                    claims[key].update(_claims(paths))
            except candidate.CandidateError as error:
                _problem(row, str(error))
            except UnsafePath:
                _problem(row, "unsafePath")
        if claims[key] and row["owner"] != "coordinator":
            _problem(row, "coordinatorRequired")
    return claims


def _ownership(tasks, claims, registered):
    earlier = {}
    for key, row in tasks.items():
        name = row.get("workspace")
        scopes = row["scopes"]
        if name:
            item = registered.get(name)
            if (not item or item["feature"] != row["feature"]
                    or sorted(item["scopes"]) != sorted(scopes)):
                _problem(row, "reservation")
        if any(other != name and (_overlap(scopes, item["scopes"])
                                  or claims[key] & workspaces._claims(item))
               for other, item in registered.items()):
            _problem(row, "reservation")
        for prior, other in earlier.items():
            if _overlap(scopes, other["scopes"]) or claims[key] & claims[prior]:
                _problem(other, "overlap")
                _problem(row, "overlap")
        earlier[key] = row


def _batch(tasks, waves):
    groups = []
    for wave in waves:
        eligible = []
        for key in wave:
            row = tasks[key]
            if row["status"] != "ready":
                continue
            if any(tasks[need]["status"] not in ("waiting", "ready") for need in row["dependsOn"]):
                _problem(row, "dependency")
                continue
            if row["dependsOn"]:
                row["status"] = "waiting"
            eligible.append(key)
        if eligible:
            groups.append(eligible)
    return groups


def _arguments(level, base, tasks):
    args = ["verify", "--level", level, "--base", base, "--json"]
    if level == "feature":
        for feature in sorted({task["feature"] for task in tasks}):
            args.extend(["--feature", feature])
    return cli.parse(args)


def _verified(root, revision, level, base, tasks):
    before = capture(root)
    if not before.clean or before.revision != revision:
        return {"status": "stale"}
    args = _arguments(level, base, tasks)
    changes = discover(root, base, snapshot=before)
    plan = build_plan(root, args, changes.paths, base=changes.base, windows=os.name == "nt")
    checks = [step.key for step in plan.steps]
    child = cli.report_for(root, args)
    evidence = before.report(capture(root))
    return _validate(child, checks, evidence, level, recipe(plan.steps))


def _validate(child, checks, evidence, level, expected_recipe):
    result = {"status": "invalidEvidence", "evidence": evidence}
    if not evidence["unchanged"] or not evidence["clean"]:
        return result
    try:
        # Project only validated IDs and statuses. Never copy a child command,
        # log, error detail, file content or environment value to the ledger.
        if (type(child["schemaVersion"]) is not int or child["schemaVersion"] != 1
                or child["evidence"] != evidence or type(child["evidence"]["version"]) is not int
                or child["evidence"]["unchanged"] is not True
                or child["evidence"]["clean"] is not True or not checks or len(child["plans"]) != 1):
            return result
        part = child["plans"][0]
        rows = part["results"]
        if (part["level"] != level or part["recipeDigest"] != expected_recipe
                or type(part["elapsedMs"]) is not int or part["elapsedMs"] < 0
                or [step["id"] for step in part["checks"]] != checks
                or [row["id"] for row in rows] != checks
                or any(type(row.get("elapsedMs")) is not int or row["elapsedMs"] < 0
                       or row["status"] not in ("passed", "failed", "blocked", "unavailable")
                       or (row["status"] == "passed" and
                           (type(row.get("exitCode")) is not int or row["exitCode"] != 0))
                       or type(row.get("reused", False)) is not bool for row in rows)
                or level != "feature" and any(row.get("reused") for row in rows)):
            return result
        failed = [row["id"] for row in rows if row["status"] != "passed"]
        result.update(checks=checks, failedChecks=failed, recipeDigest=expected_recipe,
                      elapsedMs=part["elapsedMs"],
                      reusedChecks=[row["id"] for row in rows if row.get("reused")])
        if child["status"] == "passed" and not failed:
            result["status"] = "passed"
        elif child["status"] == "failed" and any(row["status"] == "failed" for row in rows):
            result["status"] = "failed"
    except (TypeError, ValueError, KeyError, IndexError):
        pass
    return result


class _Run:
    """Every successful wave is the base of the next. No checkout is ever reused."""

    def __init__(self, source, report, tasks, fresh):
        self.source = source
        self.report = report
        self.tasks = tasks
        self.fresh = fresh
        self.revision = report["base"]
        self.passed = report["integrated"]

    def attempt(self, revision, keys, level):
        self.fresh()
        names = [*self.passed, *keys]
        with self.source.checkout(revision) as (root, tree):
            outcome = _verified(root, revision, level, self.report["base"],
                                [self.tasks[key] for key in names])
        self.report["attempts"].append(dict(outcome, level=level, tasks=names,
                                            revision=revision, tree=tree))
        self.fresh()
        return outcome["status"]

    def add(self, keys):
        group = []
        revision = self.revision
        for key in keys:
            task = self.tasks[key]
            if not set(task["dependsOn"]).issubset(self.passed):
                _problem(task, "dependency")
                continue
            merged = self.source.merge(revision, task["head"], task["base"])
            if not merged:
                _problem(task, "mergeConflict")
                continue
            group.append(key)
            revision = merged
        if not group:
            return
        status = self.attempt(revision, group, "feature")
        if status == "passed":
            self.passed.extend(group)
            self.revision = revision
            for key in group:
                self.tasks[key]["status"] = "passed"
        elif status == "failed" and len(group) > 1:
            # Bisect a failed set only after a real failed check. Retest the
            # second half with all accepted work to detect interaction failures.
            middle = len(group) // 2
            self.add(group[:middle])
            self.add(group[middle:])
        else:
            for key in group:
                self.tasks[key].update(status="failed", issue=status)

    def verify(self, level):
        for batch in self.report["batches"]:
            self.add(batch)
        if self.passed and level != "feature":
            if self.attempt(self.revision, [], level) != "passed":
                return "failed"
        if len(self.passed) == len(self.tasks):
            return "passed"
        return "partial" if self.passed else "failed"


def _last(path, key, fingerprint):
    if not plain(path):
        return None
    record = read_record(path)
    fields = {"owner", "schemaVersion", "id", "fingerprint", "base", "level", "status",
              "attempts", "integrated", "source"}
    _require(isinstance(record, dict) and set(record) == fields and record["owner"] == OWNER
             and record["id"] == key and record["schemaVersion"] == 1 and candidate.oid(record["base"])
             and record["level"] in LEVELS and record["status"] in ("passed", "failed", "partial", "stale")
             and isinstance(record["attempts"], list) and isinstance(record["source"], dict)
             and isinstance(record["integrated"], list)
             and re.fullmatch(r"[a-f0-9]{64}", record["fingerprint"]), "foreignRecord")
    return {"status": record["status"], "level": record["level"],
            "matches": record["fingerprint"] == fingerprint}


def _run(args):
    manifest = _read_manifest(args.manifest)
    tasks = _tasks(manifest)
    waves = list(_waves(tasks))
    claims = _inspect(tasks)
    reservations = _reservations(tasks, claims)
    _ownership(tasks, claims, reservations)
    batches = _batch(tasks, waves)
    initial = capture(ROOT)
    key, base = manifest["id"], manifest["base"]
    result = {
        "schemaVersion": 1, "command": "queue", "action": args.action, "id": key,
        "base": base, "level": args.level, "status": "planned",
        "clean": initial.clean, "pinned": initial.revision == base,
        "ready": [key for key, row in tasks.items() if row["status"] == "ready"],
        "tasks": list(tasks.values()), "batches": batches, "integrated": [], "attempts": [],
    }
    state = ROOT / ".local/queue"
    path = state / f"{key}.json"
    context = [manifest, initial.report(initial), batches, reservations]
    fingerprint = hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()
    if args.action == "status" and plain(ROOT / ".local", directory=True) and plain(state, directory=True):
        result["lastRun"] = _last(path, key, fingerprint)
    if args.action != "check" or not args.trust_code or args.dry_run:
        result["requiresTrust"] = True
        return result
    if not initial.clean or initial.revision != base:
        result["status"] = "stale"
        return result
    if not batches:
        result["status"] = "blocked"
        return result

    current = initial

    def fresh():
        nonlocal current
        current = capture(ROOT)
        if (current != initial or _read_manifest(args.manifest) != manifest
                or _reservations(tasks, claims) != reservations):
            raise QueueError("changedInputs")

    candidate.require_private_state(ROOT)
    directory(ROOT, ".local", "queue")
    with lease(state / "queue.lock"):
        _last(path, key, fingerprint)
        try:
            fresh()
            heads = [tasks[name]["head"] for batch in batches for name in batch]
            with candidate.temporary(ROOT, state, base, heads) as source:
                run = _Run(source, result, tasks, fresh)
                result["status"] = run.verify(args.level)
            fresh()
        except QueueError as error:
            if str(error) != "changedInputs":
                raise
            result["status"] = "stale"
            result["integrated"].clear()
            for row in result["tasks"]:
                if row["status"] == "passed":
                    row["status"] = "stale"
        result["source"] = initial.report(current)
        record = {"owner": OWNER, "fingerprint": fingerprint}
        for field in ("schemaVersion", "base", "id", "level", "status", "attempts", "integrated", "source"):
            record[field] = result[field]
        _require(len(json.dumps(record)) <= 512 * 1024, "reportLimit")
        atomic_record(path, record)
    return result


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise QueueError("arguments")


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    parser = _Parser(prog="dev queue", allow_abbrev=False)
    parser.add_argument("action", choices=("plan", "status", "check"))
    parser.add_argument("--manifest", required=True, help="Repository-relative JSON file")
    parser.add_argument("--level", choices=LEVELS, default="feature")
    parser.add_argument("--trust-code", action="store_true",
                        help="Allow the selected trusted revisions to run project checks")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    report = {"schemaVersion": 1, "status": "error", "command": "queue"}
    code = 2
    try:
        args = parser.parse_args(argv)
        _require(not args.trust_code or args.action == "check", "arguments")
        report = _run(args)
        code = 0 if report["status"] in ("passed", "planned") else 1
    except (QueueError, candidate.CandidateError) as error:
        report["code"] = str(error)
    except Busy:
        report["code"] = "busy"
    except (UnsafePath, OSError, TypeError, RecursionError, ValueError, VerificationError,
            workspaces.WorkspaceError):
        report["code"] = "unsafeInput"
    except KeyboardInterrupt:
        report["code"] = "interrupted"
        code = 130
    if "--json" in argv:
        print(json.dumps(report, sort_keys=True))
    else:
        print("Integration queue", report.get("code", report["status"]))
        for row in report.get("tasks", []):
            print(row["id"], row["owner"], row["status"], row.get("issue", ""))
        if report.get("requiresTrust"):
            print("Preview only. Review all candidate code before check --trust-code.")
    return code


if __name__ == "__main__":
    raise SystemExit(main())
