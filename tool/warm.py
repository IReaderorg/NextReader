"""Check reusable development resources. Never start, install or stop a service."""
import argparse
from contextlib import contextmanager, ExitStack
import http.client
import json
from pathlib import Path
import re
import subprocess
import sys
import time

from owned_files import Busy, UnsafePath, lease
from verification.resources import reserve
from web_build import Artifacts, BuildError
import workspaces
import warm_inputs
import warm_probes


ROOT = Path(__file__).resolve().parents[1]
SCOPED = ("server", "profile", "services", "browser", "android")
ERRORS = (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError, BuildError,
          subprocess.SubprocessError, http.client.HTTPException, workspaces.WorkspaceError)


class Arguments(ValueError):
    pass


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Arguments


def parse(argv):
    parser = Parser(allow_abbrev=False, description=__doc__)
    parser.add_argument("action", choices=("status", "check"))
    parser.add_argument("--resource", action="append", choices=("web", "gradle", *SCOPED))
    parser.add_argument("--name", help="Registered workspace, also its developer profile and service scope")
    parser.add_argument("--probe", action="store_true", help="Allow the selected read-only live probes")
    parser.add_argument("--device", help="Exact connected Android ID for this check only")
    parser.add_argument("--emulator", action="store_true", help="Require a virtual device instead of physical")
    parser.add_argument("--fixture", help="Expected profile preset")
    parser.add_argument("--preset", help="Expected synthetic service preset")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    args.resource = tuple(dict.fromkeys(args.resource or ["web"]))
    if bool(set(SCOPED).intersection(args.resource)) != (args.name is not None):
        raise Arguments
    if args.name is not None:
        args.name = workspaces._name(args.name)
    for resource, value, pattern in (("android", args.device, r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}"),
                                     ("profile", args.fixture, r"[a-z][a-z-]{0,31}"),
                                     ("services", args.preset, r"[a-z][a-z-]{0,31}")):
        if ((resource in args.resource and args.probe) != (value is not None)
                or value is not None and not re.fullmatch(pattern, value)):
            raise Arguments
    if args.emulator and not args.device:
        raise Arguments
    return args


def _result(ready, reason, **details):
    return {"ready": ready, "reason": "ready" if ready else reason, **details}


@contextmanager
def _workspace(root, name):
    state = root / ".local/workspaces"
    if not warm_inputs.existing(root, ".local", "workspaces"):
        raise UnsafePath
    with lease(state / "registry.lock"):
        item = workspaces._registry(state)[workspaces._name(name)]
        if not 0 <= time.time() - item["updated"] < workspaces.STALE_SECONDS:
            raise UnsafePath
        workspaces._runtime(state, name, item)
        yield state / name, item


def _reserved(stack, root, *lanes):
    if not stack.enter_context(reserve(root, lanes)):
        raise Busy


def _web(stack, root):
    web = Artifacts(root)
    if not web.record():
        return None
    _reserved(stack, root, "flutter")
    stack.enter_context(web.lease())
    if not web.status()["reusable"]:
        return None
    return web.record()


def _key(inputs, item):
    # serve_static reads the current web directory on each request. Require a
    # fresh web manifest independently so a Dart-only rebuild needs no restart.
    return warm_inputs.digest("serve-debug-v1", inputs, item["runtime"], item["port"])


def serve_info(root, name):
    """Fixed launch parameters for the PowerShell workspace-aware serve task only."""
    with ExitStack() as stack:
        _, item = stack.enter_context(_workspace(root, name))
        web = _web(stack, root)
        if not item["runtime"] or not item["port"] or not web:
            raise UnsafePath
        return {"port": item["port"], "key": _key(warm_inputs.server_inputs(root), item),
                "isolatedBuild": item["isolatedBuild"]}


def _check(stack, root, args, resource):
    if resource == "web":
        return _result(bool(_web(stack, root)), "noCurrentBuild")
    if resource == "gradle":
        _reserved(stack, root, "flutter")
        return _result(warm_inputs.gradle_cache(root), "coldCache", daemon="unknown")
    if not args.probe:
        return _result(False, "probeRequired")
    worker, item = stack.enter_context(_workspace(root, args.name))
    if resource == "android":
        if not item["device"]:
            return _result(False, "noReservation")
        _reserved(stack, root, "device", "flutter")
        boot, virtual, brand = warm_probes.properties(args.device)
        if boot != "1" or virtual not in ("0", "1", "") or not brand:
            return _result(False, "notBooted")
        emulator = virtual == "1" or args.device.startswith("emulator-")
        return _result(args.emulator == emulator, "wrongDeviceKind",
                       kind="emulator" if emulator else "physical",
                       samsung=not emulator and brand == "samsung")
    if not item["runtime"]:
        return _result(False, "noRuntime")
    if resource == "browser":
        if not item["browser"]:
            return _result(False, "noReservation")
        return _result(warm_probes.browser(worker), "noMatchingBrowser")
    if resource == "server":
        if not item["port"]:
            return _result(False, "noReservation")
        web = _web(stack, root)
        if not web:
            return _result(False, "noCurrentBuild")
    _reserved(stack, root, "cargo")
    server_inputs = warm_inputs.server_inputs(root)
    binary = warm_inputs.verified(root, warm_inputs.inputs(root, server_inputs),
                                  worker if item["isolatedBuild"] else None)
    if not binary:
        return _result(False, "noCurrentCli")
    if resource == "server":
        ok = warm_probes.server(binary, worker, item["port"], _key(server_inputs, item))
        return _result(ok, "noMatchingServer")
    if resource == "profile":
        return _result(warm_probes.profile(binary, worker, args.fixture), "noMatchingProfile")
    return _result(warm_probes.services(binary, worker, args.preset), "noMatchingService")


def report(root, args):
    rows = {}
    for resource in args.resource:
        try:
            with ExitStack() as stack:
                rows[resource] = _check(stack, root, args, resource)
        except Busy:
            rows[resource] = _result(False, "busy")
        except ERRORS:
            rows[resource] = _result(False, "unverified")
    return {"schemaVersion": 1, "ready": all(row["ready"] for row in rows.values()), "resources": rows}


def main(argv, root=ROOT):
    try:
        args = parse(argv)
    except (Arguments, workspaces.WorkspaceError):
        print('{"schemaVersion":1,"ready":false,"error":"arguments"}' if "--json" in argv else
              "Check the selected resources and workspace with warm --help.")
        return 2
    data = report(root, args)
    if args.json:
        print(json.dumps(data, sort_keys=True))
    else:
        for resource, result in data["resources"].items():
            print(resource, result["reason"], result.get("kind", ""))
    return int(args.action == "check" and not data["ready"])


if __name__ == "__main__":
    # An internal entry point used only to prepare an explicit workspace launch.
    try:
        name, = sys.argv[1:]
        print(json.dumps(serve_info(ROOT, workspaces._name(name))))
    except (*ERRORS, Busy):
        raise SystemExit(1) from None
