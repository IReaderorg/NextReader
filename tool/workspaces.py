"""Cooperative scope reservations for one NextReader checkout."""
import argparse
from contextlib import nullcontext
import json
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import time

from owned_files import Busy, UnsafePath, atomic_record, directory, lease, plain
from verification.changes import discover
from verification.cli import parse
from verification.plan import build_plan
from verification.scopes import FEATURES


ROOT = Path(__file__).resolve().parents[1]
OWNER = "nextreader-workspaces-v1"
MAX_WORKERS = 32
STALE_SECONDS = 24 * 60 * 60
CONTRACTS = ("engine/src/api", "engine/src/api.rs", "engine/server/src",
             "app/lib/bridge", "tool/gen_http_models.py", "app/flutter_rust_bridge.yaml")
ROOTS = {name.lower(): name for name in (
    "engine", "app", "tool", "docs", ".github", "README.md", "AGENTS.md",
    "DESIGN.md", "ARCHITECTURE.md", "PARITY.md",
)}
RESERVED = re.compile(r"(con|prn|aux|nul|com[0-9]|lpt[0-9])", re.I)


class WorkspaceError(Exception):
    def __init__(self, code, message):
        self.code = code
        super().__init__(message)


def _name(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,47}", value) \
            or RESERVED.fullmatch(value):
        raise WorkspaceError("name", "Choose a short developer profile name.")
    return value.lower()


def _scope(value):
    if not isinstance(value, str) or len(value) > 240:
        raise UnsafePath
    parts = value.replace("\\", "/").split("/")
    if parts[0].lower() not in ROOTS:
        raise UnsafePath
    parts[0] = ROOTS[parts[0].lower()]
    for part in parts:
        if (part not in (".github", ".cargo") and not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]*", part)
                or part.endswith(".") or RESERVED.fullmatch(part.split(".")[0])
                or part.lower() in {"build", "target", "generated", "frb_generated.rs",
                                    "wire_models.dart", "key.properties", "local.properties"}
                or part.lower().endswith((".keystore", ".jks", ".pem", ".key", ".sqlite", ".db"))):
            raise UnsafePath
    path = ROOT
    for part in parts:
        path /= part
        if not plain(path, directory=path.is_dir()):
            break
        if path.is_file() and path != ROOT.joinpath(*parts):
            raise UnsafePath
    return "/".join(parts)


def _overlap(first, second):
    a, b = first.lower() + "/", second.lower() + "/"
    return a.startswith(b) or b.startswith(a)


def _claims(item):
    claims = {key for key in ("browser", "device") if item[key]}
    for scope in item["scopes"]:
        if any(_overlap(scope, contract) for contract in CONTRACTS):
            claims.add("contracts")
        if scope.lower().endswith(".sql") or _overlap(scope, "engine/src/data/sqlite.rs"):
            claims.add("schema")
    return claims


def _reserve(items, name, candidate):
    if name in items or len(items) >= MAX_WORKERS:
        raise WorkspaceError("reserved", "Choose another name or release an unused workspace.")
    for existing in items.values():
        if any(_overlap(left, right) for left in candidate["scopes"] for right in existing["scopes"]):
            raise WorkspaceError("overlap", "Another workspace owns part of this scope.")
        if _claims(existing) & _claims(candidate) or (
                candidate["port"] and candidate["port"] == existing["port"]):
            raise WorkspaceError("reserved", "A shared contract, schema or runtime resource is reserved.")
    items[name] = candidate


def _unique_record(fields):
    record = dict(fields)
    if len(record) != len(fields):
        raise UnsafePath
    return record


def _read(path):
    if not plain(path):
        raise UnsafePath
    with path.open("rb") as source:
        data = source.read(512 * 1024 + 1)
    if len(data) > 512 * 1024:
        raise UnsafePath
    return json.loads(data, object_pairs_hook=_unique_record)


def _registry(state):
    path = state / "registry.json"
    items = {}
    if not plain(path):
        return items
    record = _read(path)
    if not isinstance(record, dict) or record.get("owner") != OWNER or set(record) != {"owner", "items"}:
        raise UnsafePath
    if not isinstance(record["items"], dict):
        raise UnsafePath
    for name, item in record["items"].items():
        if (_name(name) != name or set(item) != {"feature", "scopes", "browser", "device",
                                                 "port", "updated", "runtime", "isolatedBuild"}
                or item["feature"] not in FEATURES or not isinstance(item["scopes"], list)
                or not 1 <= len(item["scopes"]) <= 32
                or any(_scope(s) != s for s in item["scopes"])
                or not all(isinstance(item[key], bool) for key in ("browser", "device", "isolatedBuild"))
                or type(item["updated"]) is not int
                or item["port"] is not None and not (type(item["port"]) is int and 1024 <= item["port"] <= 65535)
                or item["runtime"] is not None and not re.fullmatch("[a-f0-9]{32}", item["runtime"])):
            raise UnsafePath
        _reserve(items, name, item)
    return items


def _write(state, items):
    atomic_record(state / "registry.json", {"owner": OWNER, "items": items})


def _port(items):
    reserved = {item["port"] for item in items.values()}
    for _ in range(12):
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
            if port >= 1024 and port not in reserved:
                return port
    raise Busy


def _occupied(port):
    if port:
        try:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", port))
        except OSError:
            return True
    return False


def _verifying(state):
    path = state / "verify.lock"
    if not plain(path):
        return False
    try:
        with lease(path):
            return False
    except Busy:
        return True


def _runtime(state, name, item, *, create=False, cleanup=False, dry=False):
    """Only remove our own marker and known, empty directories. Never walk a profile."""
    root = state / name
    marker = root / ".workspace.json"
    folders = [root / "home", root / "temp"]
    if item["port"]:
        folders.append(root / "server")
    if item["browser"]:
        folders.append(root / "browser")
    if item["isolatedBuild"]:
        folders.append(root / "cargo")
    if not item["runtime"]:
        if plain(root, directory=True):
            raise UnsafePath
        if not create or dry:
            return
        root.mkdir(mode=0o700)
        item["runtime"] = secrets.token_hex(16)
        atomic_record(marker, {"owner": OWNER, "id": item["runtime"]})
        for folder in folders:
            directory(root, folder.name)
    if (not plain(root, directory=True)
            or _read(marker) != {"owner": OWNER, "id": item["runtime"]}
            or not all(plain(folder, directory=True) for folder in folders)):
        raise UnsafePath
    if cleanup:
        if any(path not in (*folders, marker) for path in root.iterdir()) or any(
                any(folder.iterdir()) for folder in folders):
            raise WorkspaceError("data", "Preserve or move workspace data before cleanup.")
        if not dry:
            for folder in folders:
                folder.rmdir()
            marker.unlink()
            root.rmdir()


def _summary(name, item, changed):
    resources = _claims(item)
    if item["isolatedBuild"]:
        resources.add("isolatedBuild")
    return {
        "name": name, "feature": item["feature"], "scopes": item["scopes"],
        "resources": sorted(resources), "port": item["port"],
        "portBusy": _occupied(item["port"]),
        "runtime": f".local/workspaces/{name}" if item["runtime"] else None,
        "stale": time.time() - item["updated"] >= STALE_SECONDS,
        "dirty": any(_overlap(path, scope) for path in changed for scope in item["scopes"]),
    }


def _verify(state, name, item, dry):
    features = {item["feature"]}
    claims = _claims(item)
    if "schema" in claims:
        features.add("database")
    if "contracts" in claims:
        features.add("bridge")
    scopes = [token for feature in sorted(features) for token in ("--feature", feature)]
    args = ["verify", *scopes, "--json"]
    plan = build_plan(ROOT, parse(args), (), windows=os.name == "nt")
    report = {"checks": [step.key for step in plan.steps], "features": sorted(features)}
    if dry:
        return report
    script = ROOT / "tool/dev.py"
    if not plain(ROOT / "tool", directory=True) or not plain(script):
        raise UnsafePath
    root = state / name
    temp = str(root / "temp")
    env = dict(os.environ, NEXTREADER_DEV_HOME=str(root / "home"), TMPDIR=temp, TEMP=temp, TMP=temp)
    if item["isolatedBuild"]:
        env["CARGO_TARGET_DIR"] = str(root / "cargo")
    result = subprocess.run(
        [sys.executable, "-B", str(script), *args], cwd=ROOT, shell=False, env=env,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        check=False,
    )
    # Accept only stable check IDs from this plan. No SDK output or child
    # diagnostic values become part of a workspace report.
    report.update(status="failed", exitCode=result.returncode, issues=[])
    try:
        child = json.loads(result.stdout)
        if child["schemaVersion"] == 1 and len(child["plans"]) == 1:
            rows = child["plans"][0]["results"]
            report["issues"] = sorted({
                row["id"] for row in rows
                if row["status"] != "passed" and row["id"] in report["checks"]
            })
            complete = [row["id"] for row in rows] == report["checks"] and bool(rows)
            if complete and not result.returncode and child["status"] == "passed" and not report["issues"]:
                report["status"] = "passed"
    except (ValueError, KeyError, TypeError, IndexError, RecursionError):
        pass
    return report


def _run(args):
    state = ROOT / ".local/workspaces"
    dry = args.dry_run
    action = args.action
    name = args.name
    present = plain(ROOT / ".local", directory=True) and plain(state, directory=True)
    if not present and action == "create" and not dry:
        directory(ROOT, ".local", "workspaces")
    if not present and action in ("verify", "cleanup"):
        raise WorkspaceError("unknown", "Choose a registered workspace.")
    report = {"status": "planned" if dry else action}
    write = not dry and action != "status"
    # Keep one build in the shared checkout. Never hold the registry lock for
    # the duration of a test run so independent scopes can still be assigned.
    output = lease(state / "verify.lock") if write and action in ("verify", "cleanup") else nullcontext()
    with output:
        with lease(state / "registry.lock") if write else nullcontext():
            items = _registry(state)
            if action != "create" and name and name not in items:
                raise WorkspaceError("unknown", "Choose a registered workspace.")
            if action == "status":
                report["verificationBusy"] = _verifying(state)
                known = {"registry.json", "registry.lock", "verify.lock", *items}
                report["unregisteredEntries"] = present and any(
                    entry.name not in known for entry in state.iterdir()
                )
                changed = discover(ROOT, "HEAD").paths if items else ()
                report["workspaces"] = []
                for key in sorted(items):
                    if not name or key == name:
                        _runtime(state, key, items[key])
                        report["workspaces"].append(_summary(key, items[key], changed))
                return report
            if action == "create":
                item = {"feature": args.feature, "scopes": args.scope,
                        "browser": args.browser, "device": args.device, "updated": int(time.time()),
                        "isolatedBuild": args.isolated_build,
                        "port": _port(items) if args.server else None, "runtime": None}
                _reserve(items, name, item)
                changed = discover(ROOT, "HEAD").paths
                _runtime(state, name, item,
                         create=args.browser or args.server or args.isolated_build, dry=dry)
                report["workspace"] = _summary(name, item, changed)
            elif action == "cleanup":
                item = items[name]
                summary = _summary(name, item, discover(ROOT, "HEAD").paths)
                if summary["dirty"] or summary["portBusy"]:
                    raise WorkspaceError("dirty", "Finish pending edits and stop the server before cleanup.")
                _runtime(state, name, item, cleanup=True, dry=dry)
                del items[name]
            else:
                item = items[name]
                _runtime(state, name, item, create=True, dry=dry)
                item["updated"] = int(time.time())
            if write:
                _write(state, items)
        if action == "verify":
            report.update(_verify(state, name, item, dry))
    return report


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise WorkspaceError("arguments", "Check workspace arguments with --help.")


def _parse(argv):
    parser = _Parser(prog="dev workspace", allow_abbrev=False)
    parser.add_argument("action", choices=("create", "status", "verify", "cleanup"))
    parser.add_argument("--name", type=_name)
    parser.add_argument("--feature", choices=sorted(FEATURES))
    parser.add_argument("--scope", action="append", type=_scope, default=[])
    for flag in ("browser", "device", "server", "isolated-build", "dry-run", "yes", "json"):
        parser.add_argument("--" + flag, action="store_true")
    args = parser.parse_args(argv)
    if args.action != "status" and not args.name:
        parser.error("name")
    if args.action == "create":
        if not args.feature or not 1 <= len(args.scope) <= 32:
            parser.error("scope")
    elif args.feature or args.scope or args.browser or args.server or args.device or args.isolated_build:
        parser.error("create")
    if args.action == "cleanup" and not (args.yes or args.dry_run):
        raise WorkspaceError("confirmation", "Preview cleanup first, then confirm with --yes.")
    if args.yes and args.action != "cleanup":
        parser.error("cleanup")
    return args


def main(argv):
    try:
        result = _run(_parse(argv))
        code = int(result["status"] == "failed")
    except WorkspaceError as error:
        result = {"status": "error", "code": error.code, "message": str(error)}
        code = 2
    except Busy:
        result = {"status": "error", "code": "busy", "message": "A tool is busy. Retry when it finishes."}
        code = 2
    except (OSError, ValueError, TypeError, RecursionError):
        result = {"status": "error", "code": "unsafe",
                  "message": "Check the checkout and ownership of workspace paths and records."}
        code = 2
    except KeyboardInterrupt:
        result = {"status": "error", "code": "interrupted", "message": "Workspace command interrupted."}
        code = 130
    result["schemaVersion"] = 1
    if "--json" in argv:
        print(json.dumps(result, sort_keys=True))
    else:
        print(result.get("message", "Workspace " + result["status"]))
        if result.get("verificationBusy"):
            print("  Verification in progress.")
        if result.get("unregisteredEntries"):
            print("  Review unregistered workspace entries manually.")
        for item in result.get("workspaces", [result["workspace"]] if "workspace" in result else []):
            flags = [key for key in ("dirty", "stale", "portBusy") if item[key]]
            print("  ", item["name"], item["feature"], *item["resources"], *flags)
            print("    ", *item["scopes"])
            if item["runtime"]:
                print("    ", item["runtime"])
            if item["port"]:
                print("     Loopback port", item["port"])
        if "checks" in result:
            print("  ", *(result.get("issues") or result["checks"]))
    return code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
