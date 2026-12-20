"""Explicit, silent check of an app-owned Media3 session and local TTS callbacks."""
import argparse
import hashlib
import hmac
import re
import secrets
import subprocess

from android_probe_host import (
    SPEECH_PACKAGE as PACKAGE, Refused, device, issue_ticket, preflight, require, scope,
)

COMPONENT = PACKAGE + "/dev.nextreader.app.speech.SpeechProbe"
BLOCKERS = {
    "blocked": "No verified installed local voice was available.",
    "blocked.engine": "The default speech engine could not be verified.",
    "blocked.service": "No enabled speech service was visible to the test package.",
    "blocked.timeout": "The Android speech engine did not finish starting in time.",
    "blocked.init": "The Android speech engine reported a startup failure.",
    "blocked.unlisted": "The default engine was absent from the enabled speech services.",
    "blocked.local": "No eligible installed local voice was advertised.",
    "blocked.language": "The engine did not confirm local language support.",
    "blocked.selection": "The engine did not select the requested local voice.",
    "blocked.changed": "The selected voice or engine changed before synthesis.",
}


def outcome(report, run, proof):
    require(len(report) <= 16384)
    lines = report.splitlines()
    codes = [line for line in lines if line.startswith(b"INSTRUMENTATION_CODE:")]
    results = [line for line in lines if line.startswith(b"INSTRUMENTATION_RESULT:")]
    require(codes == [b"INSTRUMENTATION_CODE: -1"] and len(results) == 1)
    for result in ("passed", *BLOCKERS):
        expected = f"INSTRUMENTATION_RESULT: speech={run}:{proof}:controls:{result}".encode()
        if hmac.compare_digest(results[0], expected):
            return result
    raise Refused()


def exercise(adb, run):
    require(re.fullmatch("[0-9a-f]{32}", run))
    preflight(adb, "speech", run)
    challenge = secrets.token_hex(32).encode()
    clear = issue_ticket(adb, "speech", run, challenge + b"\n")
    try:
        report = adb("shell", "am", "instrument", "--user", "0", "-w", COMPONENT, timeout=60)
        return outcome(report, run, hashlib.sha256(challenge).hexdigest())
    finally:
        clear()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", required=True)
    parser.add_argument("--run", required=True)
    parser.add_argument("--preflight", action="store_true")
    args = parser.parse_args()
    try:
        require(re.fullmatch("[0-9a-f]{32}", args.run))
        adb = device(args.device)
        with scope("speech"):
            if args.preflight:
                preflight(adb, "speech")
                return 0
            result = exercise(adb, args.run)
        print("Verified private Media3 play, pause, paragraph navigation and stop.")
        if result in BLOCKERS:
            print("Local synthesis blocked.", BLOCKERS[result])
            return 2
        print("Verified file-only TTS callbacks using an engine-reported local voice.")
        print("Network transport, audible playback and physical controls remain unverified.")
        return 0
    except (Refused, OSError, subprocess.SubprocessError):
        print("Silent speech probe refused, failed or timed out. No system media controls were used.")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
