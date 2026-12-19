"""Small private verification receipts. SDK output and arguments stay out."""
import itertools
import json
from pathlib import Path
import re
import time
import uuid

from owned_files import Busy, UnsafePath, atomic_record, directory, lease, plain, read_record
from .resources import groups


OWNER = "nextreader.verification.v1"
LIMIT = 64
MAX_BYTES = 128 * 1024
# Only deterministic repository and model checks without native, device,
# network, generated output, deployment or build side effects are eligible.
FOCUSED = frozenset({"l10n.check", "l10n.test", "contracts.models",
                     "tooling.architecture", "architecture"})
_RESULT = {"id", "status", "exitCode", "elapsedMs", "startedMs", "waitMs", "contended", "reused"}
_STATES = {"passed", "failed", "blocked", "unavailable"}
_ERRORS = (ValueError, KeyError, TypeError, OSError, RecursionError, Busy, UnsafePath)


def _number(value):
    return type(value) is int and 0 <= value < 2**53


def _hex(value, lengths=(64,)):
    return (isinstance(value, str) and len(value) in lengths
            and re.fullmatch("[0-9a-f]+", value) is not None)


def _result(row):
    if not isinstance(row, dict) or not row.keys() <= _RESULT or not isinstance(row["id"], str):
        return False
    if groups(row["id"]) == ("exclusive",) and row["id"] != "performance.regression":
        return False
    return (
        row["status"] in _STATES and _number(row["elapsedMs"])
        and all(_number(row.get(k, 0)) for k in ("startedMs", "waitMs"))
        and type(row.get("exitCode", 0)) is int and abs(row.get("exitCode", 0)) <= 2**32
        and (row["status"] != "passed" or row.get("exitCode") == 0)
        and all(type(row.get(k, False)) is bool for k in ("contended", "reused"))
        and (not row.get("reused") or row["id"] in FOCUSED)
    )


def _plan(part):
    capacity, rows = part["capacity"], part["results"]
    return (set(part) == {"level", "recipeDigest", "elapsedMs", "capacity", "results"}
            and part["level"] in ("fast", "feature", "milestone", "release")
            and _hex(part["recipeDigest"]) and _number(part["elapsedMs"])
            and isinstance(capacity, dict)
            and set(capacity) == {"requested", "jobs", "threads", "availableMemoryMiB", "freeDiskMiB"}
            and all(_number(capacity[k]) or capacity[k] is None for k in capacity)
            and capacity["jobs"] in (1, 2, 3) and capacity["requested"] in (None, 1, 2, 3)
            and _number(capacity["threads"])
            and isinstance(rows, list) and len(rows) <= 128 and all(map(_result, rows))
            and len({row["id"] for row in rows}) == len(rows)
            and (part["level"] in ("fast", "feature") or not any(r.get("reused") for r in rows)))


def _valid(record):
    scope = record["evidence"]
    return (record["owner"] == OWNER and record["schemaVersion"] == 1
            and type(record["schemaVersion"]) is int
            and set(record) == {"schemaVersion", "owner", "command", "recordedAtMs",
                                "runId", "evidence", "status", "plans"}
            and _hex(record["runId"], (32,)) and _number(record["recordedAtMs"])
            and record["status"] in ("passed", "failed", "no_changes")
            and record["command"] in ("verify", "test")
            and set(scope) == {"revision", "version", "inputDigest", "environmentDigest",
                               "unchanged", "clean"}
            and type(scope["version"]) is int and scope["version"] == 1
            and _hex(scope["revision"], (40, 64)) and _hex(scope["inputDigest"])
            and _hex(scope["environmentDigest"])
            and type(scope["clean"]) is bool and type(scope["unchanged"]) is bool
            and isinstance(record["plans"], list) and 1 <= len(record["plans"]) <= 2
            and all(map(_plan, record["plans"])))


def _load(path):
    record = read_record(path, MAX_BYTES)
    if not _valid(record) or record["runId"] + ".json" != path.name:
        raise ValueError
    return record


def _records(root):
    folder = root
    for part in (".local", "verification", "evidence"):
        folder = folder / part
        if not plain(folder, directory=True):
            return []
    entries = list(itertools.islice(folder.iterdir(), LIMIT + 1))
    if len(entries) > LIMIT:
        raise ValueError
    return sorted(map(_load, entries), key=lambda r: r["recordedAtMs"], reverse=True)


def read(root: Path) -> list[dict]:
    try:
        return _records(root)
    except _ERRORS:
        return []


def save(root: Path, report) -> str | None:
    """Best effort. An unowned, corrupt or busy ledger never blocks a check."""
    try:
        plans = [{
            "level": p["level"], "recipeDigest": p["recipeDigest"],
            "elapsedMs": p["elapsedMs"], "capacity": p["capacity"],
            "results": [{k: row[k] for k in _RESULT if k in row} for row in p["results"]],
        } for p in report["plans"]]
        key = uuid.uuid4().hex
        doc = {"schemaVersion": 1, "owner": OWNER, "runId": key,
               "command": report["command"], "recordedAtMs": time.time_ns() // 1_000_000,
               "status": report["status"], "plans": plans, "evidence": report["evidence"]}
        if not _valid(doc) or len(json.dumps(doc)) > MAX_BYTES:
            return None
        state = directory(root, ".local", "verification")
        with lease(state / "ledger.lock"):
            folder = directory(state, "evidence")
            rows = _records(root)
            if rows:
                doc["recordedAtMs"] = max(doc["recordedAtMs"], rows[0]["recordedAtMs"] + 1)
                if not _number(doc["recordedAtMs"]):
                    return None
            if len(rows) == LIMIT:
                old = folder / (rows[-1]["runId"] + ".json")
                if _load(old) != rows[-1]:
                    return None
                old.unlink()
            path = folder / (key + ".json")
            if plain(path):
                return None
            atomic_record(path, doc)
            return key
    except _ERRORS:
        return None


def reusable(root, snapshot, command, level, recipe, expected=None):
    if not snapshot.clean or level not in ("feature", "fast"):
        return set()
    for run in read(root):
        if run["command"] != command or run["evidence"] != snapshot.report(snapshot):
            continue
        for plan in run["plans"]:
            if plan["level"] != level or plan["recipeDigest"] != recipe:
                continue
            if expected is not None and tuple(row["id"] for row in plan["results"]) != expected:
                return set()
            if run["status"] != "passed" or any(
                row["status"] != "passed" or row.get("exitCode", 0) != 0
                for row in plan["results"]
            ):
                return set()
            # Reuse only results from a real execution, never a cache of a cache.
            return FOCUSED.intersection(row["id"] for row in plan["results"]
                                        if not row.get("reused"))
    return set()
