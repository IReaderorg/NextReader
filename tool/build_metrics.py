"""Measure locked Rust library builds and individual distribution artifacts."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import stat
import subprocess
from tempfile import TemporaryDirectory
import time
import zlib


ROOT = Path(__file__).resolve().parents[1]


class MeasurementError(Exception):
    """Only stable codes from this module may enter a report."""


def cargo(root, env, *args):
    try:
        result = subprocess.run(
            ["cargo", *args, "--locked", "--offline"],
            cwd=root / "engine", env=env, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, encoding="utf-8", errors="replace", timeout=1800,
        )
    except FileNotFoundError:
        raise MeasurementError("cargo.missing") from None
    except subprocess.TimeoutExpired:
        raise MeasurementError("cargo.timeout") from None
    if result.returncode:
        raise MeasurementError("cargo.failed")
    return result.stdout.splitlines()


@contextmanager
def build_environment(root, args):
    env = os.environ.copy()
    if args.no_debug_info:
        env["CARGO_PROFILE_DEV_DEBUG"] = "0"
    if not args.cold:
        yield env
        return
    base = root.resolve() / ".local"
    base.mkdir(exist_ok=True)
    if base.resolve(strict=True) != base:
        raise MeasurementError("cache.invalid")
    # Only this invocation's new directory is disposable. Never clean a
    # caller's CARGO_TARGET_DIR or the workspace's normal build cache.
    with TemporaryDirectory(prefix="cargo-metrics-", dir=base) as target:
        env["CARGO_TARGET_DIR"] = target
        env["CARGO_BUILD_BUILD_DIR"] = target
        yield env


def build(root, env, args):
    flags = ["build", "--lib", "-p", args.package, "--jobs", str(args.jobs),
             "--message-format=json"]
    if args.release:
        flags.append("--release")
    start = time.perf_counter_ns()
    lines = cargo(root, env, *flags)
    elapsed = time.perf_counter_ns() - start
    fresh = compiled = 0
    outputs = {}
    finished = False
    for line in lines:
        message = json.loads(line)
        if message["reason"] == "build-finished":
            finished = message["success"]
        if message["reason"] != "compiler-artifact":
            continue
        if message["fresh"]:
            fresh += 1
        else:
            compiled += 1
        if message["target"]["name"] != args.package.replace("-", "_"):
            continue
        for filename in message["filenames"]:
            artifact = Path(filename)
            if artifact.suffix in {".rlib", ".dll", ".so", ".dylib", ".a", ".pdb"}:
                outputs[artifact.suffix] = artifact.stat().st_size
    if not finished or not outputs:
        raise MeasurementError("cargo.output")
    return {"elapsedMs": round(elapsed / 1_000_000, 3), "compiled": compiled,
            "fresh": fresh, "outputs": outputs}


def rust(root, args):
    with build_environment(root, args) as env:
        samples = [build(root, env, args) for _ in range(args.repeat)]
    return {"package": args.package, "profile": "release" if args.release else "dev",
            "coldTarget": args.cold, "jobs": args.jobs, "noDebugInfo": args.no_debug_info,
            "samples": samples}


def dependencies(root, args):
    lines = cargo(root, os.environ.copy(), "tree", "-p", args.package, "--prefix", "none",
                  "--edges", "normal,build", "--format", "{p}")
    versions = {}
    macros = set()
    for line in lines:
        match = re.match(r"^([\w-]+) v([\w.+-]+)(?:\s|$)", line)
        if not match:
            raise MeasurementError("cargo.output")
        name, version = match.groups()
        versions.setdefault(name, set()).add(version)
        if "(proc-macro)" in line:
            macros.add(name)
    if not versions:
        raise MeasurementError("cargo.output")
    return {"package": args.package, "packages": sum(map(len, versions.values())),
            "duplicates": {k: sorted(v) for k, v in versions.items() if len(v) > 1},
            "procMacros": sorted(macros)}


def artifact_size(path, gzip):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise MeasurementError("file.invalid")
    row = {"bytes": info.st_size}
    if gzip:
        # Count a single gzip stream. No extraction, temporary file or embedded filename.
        stream = zlib.compressobj(9, wbits=31)
        size = 0
        remaining = info.st_size
        with path.open("rb") as source:
            while remaining:
                chunk = source.read(min(remaining, 256 * 1024))
                if not chunk:
                    raise MeasurementError("file.changed")
                remaining -= len(chunk)
                size += len(stream.compress(chunk))
            if source.read(1):
                raise MeasurementError("file.changed")
        row["gzipBytes"] = size + len(stream.flush())
    return row


def sizes(_root, args):
    files = [artifact_size(path, args.gzip) for path in args.paths]
    return {"files": files, "totalBytes": sum(row["bytes"] for row in files)}


def arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="emit compact versioned JSON")
    commands = parser.add_subparsers(dest="operation", required=True)
    build_cmd = commands.add_parser("rust", help="time a Cargo library build")
    build_cmd.set_defaults(run=rust)
    build_cmd.add_argument("--jobs", type=int, choices=range(1, 17), default=2)
    build_cmd.add_argument("--repeat", type=int, choices=range(1, 11), default=1)
    build_cmd.add_argument("--cold", action="store_true",
                           help="create one private temporary target for the entire sequence")
    profile = build_cmd.add_mutually_exclusive_group()
    profile.add_argument("--release", action="store_true")
    profile.add_argument("--no-debug-info", action="store_true",
                         help="set CARGO_PROFILE_DEV_DEBUG=0 for this command only")
    deps = commands.add_parser("dependencies", help="inspect the active Cargo tree")
    deps.set_defaults(run=dependencies)
    for command in [build_cmd, deps]:
        command.add_argument("--package", default="nextreader_engine")
    files = commands.add_parser("sizes", help="report byte counts in file argument order")
    files.set_defaults(run=sizes)
    files.add_argument("paths", nargs="+", type=Path)
    files.add_argument("--gzip", action="store_true", help="also measure gzip level 9")
    return parser.parse_args(argv)


def main(argv=None, *, root=ROOT):
    args = arguments(argv)
    report = {"version": 1, "operation": args.operation}
    try:
        if hasattr(args, "package") and not re.fullmatch(r"[a-zA-Z0-9_][\w-]*", args.package):
            raise MeasurementError("package.invalid")
        report.update(args.run(root, args))
    except KeyboardInterrupt:
        report["error"] = "interrupted"
    except MeasurementError as error:
        report["error"] = str(error)
    except OSError:
        report["error"] = "file.invalid" if args.operation == "sizes" else "build.io"
    except (ValueError, KeyError, TypeError):
        report["error"] = "cargo.output"
    print(json.dumps(report, indent=None if args.json else 2, sort_keys=True))
    if report.get("error") == "interrupted":
        return 130
    return int("error" in report)


if __name__ == "__main__":
    raise SystemExit(main())
