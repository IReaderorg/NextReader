"""Execute a resource-bounded plan, with one result per check and no raw SDK logs."""
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from contextlib import ExitStack
from graphlib import CycleError, TopologicalSorter
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import time
from zipfile import BadZipFile, ZipFile
from zlib import error as CompressionError

from cli_package import check_binary_paths

from . import VerificationError
from .failures import android_result, cargo_result, flutter_result
from .ledger import FOCUSED
from .resources import groups, reserve


def invoke(step, root: Path) -> int | tuple[int, tuple[str, ...]]:
    argv = list(step.argv)
    if argv[0] == "python":
        argv[0] = sys.executable
    elif argv[0] in ("flutter", "dart"):
        # Windows CreateProcess does not expand PATHEXT to find the SDK's
        # .bat launchers. Only the static arguments in plan.py reach them.
        executable = shutil.which(argv[0])
        if not executable:
            raise FileNotFoundError
        argv[0] = executable
    elif step.key == "android.unit":
        argv[0] = str(root / step.cwd / argv[0])
    if step.key == "web.lan":
        binary = "nextreader-server.exe" if os.name == "nt" else "nextreader-server"
        argv[-1] = str(Path(os.environ.get("CARGO_TARGET_DIR") or "target") / "debug" / binary)
    # Pass only reviewed command tokens. Test logs may include source text,
    # paths, API data or device identities, even on a successful run.
    options = dict(cwd=root / step.cwd, env=dict(os.environ, PUB_HOSTED_URL="https://pub.dev"),
                   shell=False, stdin=subprocess.DEVNULL)
    if step.key == "flutter.test":
        return flutter_result(argv, **options)
    if step.key == "native.android":
        return android_result(argv, **options)
    if (step.key.endswith(".test") or step.key == "rust.clippy") and "cargo" in groups(step.key):
        return cargo_result(argv, **options)
    return subprocess.run(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          check=False, **options).returncode


def _validate(steps, jobs):
    dependencies = {step.key: set(step.requires) for step in steps}
    if not 1 <= jobs <= 3 or len(dependencies) != len(steps) or any(
        not required.issubset(dependencies) for required in dependencies.values()
    ):
        raise VerificationError("Invalid verification limits or prerequisites.")
    try:
        TopologicalSorter(dependencies).prepare()
    except CycleError as error:
        raise VerificationError("Verification prerequisites contain a cycle.") from error


def _pub_lock(path):
    try:
        return path.read_bytes()
    except OSError:
        return None


def _windows_bundle_ready(app):
    # Flutter selects its host architecture. Another build tree can be stale.
    override = os.environ.get("FLUTTER_HOST_ARCH", "").lower()
    arch = override if override in ("x64", "arm64") else (
        "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x64"
    )
    bundle = app / "build/windows" / arch / "runner/Release"
    runner = bundle / "nextreader.exe"
    if runner.is_symlink() or not runner.is_file() or not runner.stat().st_size:
        return False
    forbidden = {"nextreader_speech.lib", "nextreader_vault.lib"}
    try:
        home = Path.home()
        for item in bundle.rglob("*"):
            if item.is_symlink() or item.name.casefold() in forbidden:
                return False
            if item.suffix.lower() in (".exe", ".dll", ".so"):
                with item.open("rb") as stream:
                    check_binary_paths(stream, (home,))
    except (OSError, RuntimeError, ValueError):
        return False
    return True


def _android_bundle_ready(apk):
    # The platform check covers identity, ABI and required entries. Scan the
    # compiled libraries too. Flutter can embed the registrant's file URI.
    if apk.is_symlink() or not apk.is_file():
        return False
    try:
        home = Path.home()
        with ZipFile(apk) as package:
            libraries = [item for item in package.infolist()
                         if item.filename.startswith("lib/") and item.filename.endswith(".so")]
            if not libraries or sum(item.file_size for item in libraries) > 512 * 1024 * 1024:
                return False
            for item in libraries:
                with package.open(item) as stream:
                    check_binary_paths(stream, (home,))
    except (OSError, RuntimeError, ValueError, BadZipFile, EOFError, CompressionError):
        return False
    return True


def _check(step, root, release_lock=None):
    def lock_current():
        if release_lock is None:
            return True
        path, expected = release_lock
        return expected is not None and _pub_lock(path) == expected

    started = time.monotonic()
    try:
        approved = lock_current()
        outcome = invoke(step, root) if approved else 1
        code, suites = outcome if isinstance(outcome, tuple) else (outcome, ())
        invalid_lock = not approved or not lock_current()
        if invalid_lock:
            code = code or 1
        row = {"status": "passed" if code == 0 else "failed", "exitCode": code}
        if invalid_lock:
            row["hint"] = "pubspec.lock changed or is unavailable. Discard release outputs before rebuilding."
        elif code == 0 and step.key == "windows.package" and not _windows_bundle_ready(root / step.cwd):
            row.update(status="failed", exitCode=1,
                       hint="Check the Windows release runner, exclude static libraries and build outside the user profile.")
        elif code == 0 and step.key == "android.package" and not _android_bundle_ready(
            root / "app/build/app/outputs/flutter-apk/app-release.apk"
        ):
            row.update(status="failed", exitCode=1,
                       hint="Check the APK libraries and rebuild outside the user profile.")
        elif code and suites and step.key == "flutter.test":
            row["hint"] = "From app, run flutter test --no-pub " + " ".join(suites)
        elif code and suites and step.key == "native.android":
            row["hint"] = (f"From the project root, run ./tool/dev.ps1 native -Device <id>. "
                           f"Android probe {suites[0]}.")
        elif code and suites:
            lint = step.key == "rust.clippy"
            command = "clippy" if lint else "test"
            suffix = " -- -D warnings" if lint else ""
            row["hint"] = f"From engine, run cargo {command} --locked " + " ".join(suites) + suffix
        elif code:
            row["hint"] = "Run this check separately to inspect the local SDK output."
    except OSError:
        row = {"status": "failed", "hint": "Check this tool's installation and working directory."}
    return {**row, "elapsedMs": round((time.monotonic() - started) * 1000)}


def execute(steps, root, *, progress=None, events=None, jobs=1, reuse=()):
    """Run a bounded DAG. Return results in plan order, even after failures.

    Only the coordinator admits work, acquires locks and reports progress.
    A blocked lock never holds up a different ready resource. The outer
    ExitStack releases all leases after in-flight children finish on interrupt.
    """
    steps = list(steps)
    _validate(steps, jobs)
    # Pin the same input for pub get --enforce-lockfile and every release
    # target. A changed lock must never become the next build's baseline.
    releases = {step.key for step in steps
                if step.argv[:2] == ("flutter", "build") and "--release" in step.argv}
    release_lock = None
    if releases:
        lockfile = root / "app/pubspec.lock"
        release_lock = (lockfile, _pub_lock(lockfile))
    remaining = list(steps)
    # Native plans include a long serialized Flutter sequence. Admit its
    # first eligible check alongside independent work. Preserve order within
    # each lane and keep the original plan for stable output and receipts.
    if jobs > 1 and any(step.key in ("native.android", "native.windows") for step in steps):
        remaining.sort(key=lambda step: "flutter" not in groups(step.key))
    started = time.monotonic()
    next_update = 30_000
    rows, running, ready, contention = {}, {}, {}, set()

    def elapsed():
        return round((time.monotonic() - started) * 1000)

    def report(key):
        if events:
            row = rows[key]
            status = "reused" if row.get("reused") else row["status"]
            # Only _check's redacted failure can carry a replay.
            # Never forward a plan's unavailable reason, argv or raw logs.
            if status == "failed" and row.get("exitCode") and row["hint"].startswith("From "):
                events(key, status, row["elapsedMs"], replay=row["hint"])
            else:
                events(key, status, row["elapsedMs"])

    with ExitStack() as pending, ThreadPoolExecutor(max_workers=jobs) as pool:
        while remaining or running:
            if events and (now := elapsed()) >= next_update:
                for step, _, _ in running.values():
                    events(step.key, "running", now - rows[step.key]["startedMs"])
                if not running:
                    for step in remaining:
                        if step.key in contention:
                            events(step.key, "waiting", now - ready[step.key])
                            break
                next_update = now + 30_000
            made_progress = False
            for step in remaining.copy():
                requires = set(step.requires)
                if not requires.issubset(rows) or any(rows[k]["status"] == "running" for k in requires):
                    continue
                key = step.key
                ready.setdefault(key, elapsed())
                if len(running) >= jobs:
                    continue
                if step.unavailable or any(rows[dep]["status"] != "passed" for dep in requires):
                    rows[key] = {"id": key, "status": "unavailable" if step.unavailable else "blocked",
                                 "hint": step.unavailable or "Fix the failed prerequisite and rerun.",
                                 "elapsedMs": 0, "waitMs": 0}
                elif key in reuse and key in FOCUSED:
                    rows[key] = {"id": key, "status": "passed", "exitCode": 0, "elapsedMs": 0,
                                 "waitMs": 0, "reused": True}
                else:
                    resources = set(groups(key))
                    active = {name for _, names, _ in running.values() for name in names}
                    if running and ("exclusive" in active or "exclusive" in resources or active & resources):
                        contention.add(key)
                        continue
                    lease = ExitStack()
                    if not lease.enter_context(reserve(root, resources)):
                        lease.close()
                        contention.add(key)
                        continue
                    pending.callback(lease.close)
                    if progress:
                        progress(key)
                    if events:
                        events(key, "started", 0)
                    offset = elapsed()
                    rows[key] = {"id": key, "status": "running", "startedMs": offset,
                                 "waitMs": offset - ready[key], "contended": key in contention}
                    guard = release_lock if key in releases else None
                    running[pool.submit(_check, step, root, guard)] = (step, resources, lease)
                if rows[key]["status"] != "running":
                    report(key)
                remaining.remove(step)
                made_progress = True
            if running:
                timeout = max(0, next_update - elapsed()) / 1000 if events else None
                done, _ = wait(running, timeout=timeout, return_when=FIRST_COMPLETED)
                for future in done:
                    step, _, lease = running.pop(future)
                    lease.close()
                    rows[step.key].update(future.result())
                    report(step.key)
            elif remaining and not made_progress:
                # A cooperating process owns all ready resources. Retain every
                # check and wait for its lease without busy-spinning.
                time.sleep(0.1)
    return [rows[step.key] for step in steps]
