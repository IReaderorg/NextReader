"""Two-launch queue probe with an authenticated, recoverable stop checkpoint."""
import argparse
import base64
import contextlib
import hashlib
import hmac
import json
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import time

from android_probe_host import (
    DOWNLOAD_PACKAGE as PACKAGE, Refused, check_recovery, device, home, issue_ticket,
    interrupted_owner, preflight, require, scope,
)
import owned_files

ACTIVITY = PACKAGE + "/dev.nextreader.app.MainActivity"
CHAPTERS = 96
MAX_WASM = 8 * 1024 * 1024
STAGES = frozenset(("profile", "engine", "fixture", "handoff", "library", "scheduling",
                    "checkpoint", "reopen", "reopenQueue", "reopenMissing", "reopenBound",
                    "reopenChapters", "reopenPoll", "reopenIdle", "reopenPartial",
                    "offline", "resume", "dispatch", "resuming",
                    "paused", "failed", "content", "finish", "cleanup"))
BOOT = ("entry", "binding", "directories", "cache", "ticket", "connected", "failed")


class Ticket:
    """One private launch and one response, including the stopped queue bound."""

    def __init__(self, phase, maximum=CHAPTERS - 1):
        require(phase in ("seed", "recover", "finish") and type(maximum) is int and 32 <= maximum < CHAPTERS)
        self.phase = phase
        self.receipt = secrets.token_hex(32)
        self.pid = None
        self.failure = None
        self.maximum = maximum
        self.remaining = None

    def accept(self, response):
        require(self.pid is None and self.failure is None)
        require(len(response) <= 144 and response.endswith(b"\n"))
        parts = response[:-1].split(b":")
        require(len(parts) == 4 and hmac.compare_digest(parts[0], self.receipt.encode())
                and parts[1] == self.phase.encode())
        if parts[2] == b"failure":
            stage = next((name for name in STAGES if parts[3] == name.encode()), None)
            require(stage)
            self.failure = stage
        else:
            require(re.fullmatch(rb"[1-9][0-9]{0,8}", parts[2])
                    and re.fullmatch(rb"[1-9][0-9]?|0", parts[3]))
            remaining = int(parts[3])
            minimum = {"seed": 32, "recover": 1, "finish": 0}[self.phase]
            require(minimum <= remaining <= self.maximum)
            self.pid = int(parts[2])
            self.remaining = remaining


def private(adb, script, **kwargs):
    return adb("shell", "-T", "run-as", PACKAGE, "sh", "-c", shlex.quote(script), **kwargs)


def clear_owned(adb, path, data):
    # Only for paths assembled below from a validated build ID and phase.
    # Check the bytes, link count and object type again immediately before cleanup.
    private(adb, f"""
set -eu
[ ! -L cache ] && [ ! -L {path} ] || exit 1
[ -e {path} ] || exit 0
[ -f {path} ] && [ "$(stat -c %h {path})" = 1 ] || exit 1
[ "$(wc -c <{path})" -eq {len(data)} ] || exit 1
sum=$(sha256sum {path})
[ "${{sum%% *}}" = "{hashlib.sha256(data).hexdigest()}" ] || exit 1
unlink {path}
""")


@contextlib.contextmanager
def fixture_file(adb, run, wasm):
    """Stage only the compiled fixture, without forwarding a TCP port on a personal device."""
    require(re.fullmatch("[0-9a-f]{32}", run) and 0 < len(wasm) <= MAX_WASM)
    path = f"cache/download-{run}.wasm"
    # Windows adb can truncate stdin at the first DOS end-of-file byte.
    # A bounded ASCII stream also removes CR/LF translation from this handoff.
    script = (
        "set -euC; umask 077; [ ! -L cache ]; mkdir -p cache; "
        f"[ ! -L {path} ]; [ ! -e {path} ]; toybox base64 -d > {path}; "
        f'[ "$(wc -c <{path})" -eq {len(wasm)} ]; '
        f'sum=$(sha256sum {path}); [ "${{sum%% *}}" = "{hashlib.sha256(wasm).hexdigest()}" ]'
    )
    private(adb, script, payload=base64.b64encode(wasm), timeout=60)
    try:
        yield
    finally:
        clear_owned(adb, path, wasm)


def deliver(adb, run, digest, ticket, previous_run=None):
    require(re.fullmatch("[0-9a-f]{32}", run))
    require(re.fullmatch("[0-9a-f]{64}", digest))
    if ticket.phase == "finish":
        require(previous_run and previous_run != run and re.fullmatch("[0-9a-f]{32}", previous_run))
    else:
        require(previous_run is None)
    payload = json.dumps({
        "run": run, "sha256": digest, "phase": ticket.phase,
        "owner": previous_run or run,
        "receipt": ticket.receipt, "maximum": ticket.maximum,
    }).encode() + b"\n"
    return issue_ticket(adb, "download", run, payload)


def await_reply(adb, run, item):
    require(re.fullmatch("[0-9a-f]{32}", run))
    path = f"cache/download-{run}-{item.phase}.reply"
    # Poll on device to avoid an adb process per tick. The proof stays inside
    # run-as and stdout goes directly to our parser. No raw logcat or UI data.
    script = f"""
set -eu
i=0
while [ "$i" -lt 100 ]; do
  [ ! -L cache ] && [ ! -L {path} ] || exit 1
  if [ -e {path} ]; then
    [ -f {path} ] && [ "$(stat -c %h {path})" = 1 ] || exit 1
    [ "$(wc -c <{path})" -le 144 ] || exit 1
    if [ "$(wc -l <{path})" -eq 1 ]; then
      head -c 145 {path}
      exit 0
    fi
  fi
  i=$((i + 1))
  sleep 0.1
done
"""
    deadline = time.monotonic() + (300 if item.phase == "recover" else 180)
    while time.monotonic() < deadline:
        reply = private(adb, script, timeout=30)
        if reply:
            # Windows adb may convert the terminal LF to CRLF on stdout.
            # The signed Dart entrypoint wrote exactly one LF to the file.
            if reply.endswith(b"\r\n"):
                reply = reply[:-2] + b"\n"
            item.accept(reply)
            return lambda: clear_owned(adb, path, reply)
        stage = boot_stage(adb, run)
        if stage == "failed":
            break
    stage = boot_stage(adb, run)
    print(f"Download probe during {item.phase} reached {stage}.", flush=True)
    raise Refused()


def boot_stage(adb, run):
    """Return one static stage for this build only. Filter on device."""
    require(re.fullmatch("[a-f0-9]{32}", run))
    try:
        pid = adb("shell", "pidof", PACKAGE).strip()
        if not re.fullmatch(rb"[1-9][0-9]{0,8}", pid):
            return "unknown"
        line = (
            f"logcat -d --pid={pid.decode()} -v raw -s flutter:I '*:S' | "
            f"sed -n 's/^NextReader jobs {run} \\([a-z]*\\)$/\\1/p' | tail -n 1"
        )
        stage = adb("shell", "-T", "sh", "-c", shlex.quote(line)).strip()
        return next((key for key in BOOT if key.encode() == stage), "unknown")
    except (Refused, OSError, subprocess.SubprocessError):
        return "unknown"


def verify_process(adb, pid, previous=None):
    require(pid and pid != previous)
    require(adb("shell", "pidof", PACKAGE).strip() == str(pid).encode())


def fixture():
    root = Path(__file__).resolve().parents[1]
    path = root / "engine/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
    require(path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(root))
    with path.open("rb") as source:
        payload = source.read(MAX_WASM + 1)
    require(payload.startswith(b"\0asm\1\0\0\0") and len(payload) <= MAX_WASM)
    return payload


def _handoff(record, digest, remaining):
    require(type(remaining) is int and 32 <= remaining < CHAPTERS)
    return {
        "tag": "nextreader.download-stopped.v1", "apk": record["sha256"],
        "run": record["identity"]["owner"], "fixture": digest, "remaining": remaining,
    }


def checkpoint(record, digest, remaining):
    owned_files.atomic_record(home() / (record["sha256"] + ".stopped.json"),
                              _handoff(record, digest, remaining))


def resume_seed(adb, digest):
    record = check_recovery(adb)
    run = record["identity"]["owner"]
    try:
        saved = owned_files.read_record(home() / (record["sha256"] + ".stopped.json"), 512)
    except (ValueError, RecursionError) as error:
        raise Refused() from error
    require(type(saved) is dict and saved == _handoff(record, digest, saved.get("remaining")))
    remaining = saved["remaining"]
    # Never stop a process on the strength of a historical receipt.
    command = f"command -v pidof >/dev/null || exit 1; pidof {PACKAGE} >/dev/null; [ $? = 1 ] && echo stopped"
    require(adb("shell", "-T", "sh", "-c", shlex.quote(command)).strip() == b"stopped")
    return run, remaining


def launch(adb, run, digest, item, previous_run=None):
    clear = deliver(adb, run, digest, item, previous_run)
    try:
        adb("shell", "am", "start", "--user", "0", "-n", ACTIVITY)
        clear_response = await_reply(adb, run, item)
    finally:
        if item.pid is None:
            clear()
    if item.failure in STAGES:
        clear_response()
        print(f"Download probe stopped in {item.phase} at {item.failure}.")
        raise Refused()
    print(f"Authenticated the {item.phase} reply.", flush=True)
    return clear_response


def finish_interrupted(adb, run, previous_run, wasm):
    # A previous host may have missed a checkpoint while the worker kept
    # running. Validate the original selection and data in the signed app.
    # Never stop a process or claim a successful restart on this path.
    check_recovery(adb, run, owner=previous_run)
    item = Ticket("finish")
    clear_response = launch(adb, run, hashlib.sha256(wasm).hexdigest(), item, previous_run)
    verify_process(adb, item.pid)
    clear_response()
    print("Validated the finishing process and consumed its reply.", flush=True)
    preflight(adb, "download", run)
    print("Verified the interrupted fixture and its offline content. Run a fresh restart test.")


def exercise(adb, run, wasm):
    digest = hashlib.sha256(wasm).hexdigest()
    resumed = None
    if run is None:
        run, resumed = resume_seed(adb, digest)
    else:
        require(re.fullmatch("[0-9a-f]{32}", run))
        record = preflight(adb, "download", run)
    previous = None
    maximum = resumed if resumed is not None else CHAPTERS - 1
    with fixture_file(adb, run, wasm) if resumed is None else contextlib.nullcontext():
        for phase in (("recover",) if resumed is not None else ("seed", "recover")):
            if phase == "recover" and resumed is None:
                check_recovery(adb, run)
            print(f"Verified the signed profile for {phase}.", flush=True)
            item = Ticket(phase, maximum)
            clear_response = launch(adb, run, digest, item)
            verify_process(adb, item.pid, previous)
            if phase == "seed":
                previous = item.pid
                maximum = item.remaining
                # Only the authenticated, verified disposable app is stopped.
                adb("shell", "am", "force-stop", "--user", "0", PACKAGE)
                print("Authenticated probe process stopped. Recording the recovery checkpoint.", flush=True)
                checkpoint(record, digest, item.remaining)
                print("Verified partially completed queue and stopped the isolated probe.", flush=True)
            clear_response()
    if resumed is not None:
        print("Recovered the authenticated checkpoint. Run a fresh probe for a full measurement.")
        return
    print("Verified scheduled restart, paused and cancelled selections, and offline chapters.")


class SchedulingDeferred(Refused):
    pass


def require_scheduling_window(adb):
    # WorkManager may be deferred beyond the bounded probe while in Doze.
    # Only observe state. Do not wake the device or modify its power policy.
    for mode in ("deep", "light"):
        state = adb("shell", "cmd", "deviceidle", "get", mode).strip()
        if state in (b"IDLE", b"IDLE_MAINTENANCE", b"OVERRIDE"):
            print("Android is idle. Wait for normal foreground use before testing scheduled work.")
            raise SchedulingDeferred()


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--device", required=True)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--run")
    action.add_argument("--resume", action="store_true")
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument("--interrupted-owner", action="store_true")
    parser.add_argument("--finish")
    args = parser.parse_args()
    try:
        require((args.resume and not args.preflight) or
                (args.run and re.fullmatch("[0-9a-f]{32}", args.run)))
        adb = device(args.device)
        wasm = fixture()
        with scope("download"):
            if args.interrupted_owner:
                require(args.run and args.preflight and not args.finish)
                print(interrupted_owner(adb))
            elif args.finish is not None:
                require(args.run and not args.preflight)
                finish_interrupted(adb, args.run, args.finish, wasm)
            elif args.preflight:
                preflight(adb, "download")
                require_scheduling_window(adb)
            else:
                require_scheduling_window(adb)
                exercise(adb, args.run, wasm)
    except SchedulingDeferred:
        return 2
    except (Refused, OSError, subprocess.SubprocessError) as error:
        # Report only a fixed operation name. A subprocess exception can
        # contain a serial, path or an entire command line.
        trace = error.__traceback__
        operation = "preflight"
        while trace:
            name = trace.tb_frame.f_code.co_name
            if name in {"_trusted", "_profile", "_installed", "fixture", "fixture_file",
                        "resume_seed", "check_recovery", "verify_process", "accept", "deliver",
                        "issue_ticket", "clear_owned", "launch", "checkpoint", "await_reply",
                        "preflight", "interrupted_owner", "require_scheduling_window"}:
                operation = name.lstrip("_")
            trace = trace.tb_next
        print(f"Last checked operation: {operation}.")
        print("Download probe refused, failed or timed out. Preserve the isolated app for review.")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
