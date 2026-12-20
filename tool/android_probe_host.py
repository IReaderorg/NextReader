"""Install and bind isolated, signed, test-only Android jobs and voice probes."""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

import owned_files
from render_report import Invalid
import startup_device as apk

ROOT = Path(__file__).resolve().parents[1]
DOWNLOAD_PACKAGE = "dev.nextreader.app.probe.jobs"
SPEECH_PACKAGE = "dev.nextreader.app.probe.voice"
PACKAGES = {"download": DOWNLOAD_PACKAGE, "speech": SPEECH_PACKAGE}
TAG = "nextreader.android-probe.v1"


class Refused(Exception):
    pass


def require(condition):
    if not condition:
        raise Refused()


def device(serial):
    require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}", serial))
    def adb(*args, payload=None, timeout=20):
        require(0 < timeout <= 90)
        reply = subprocess.run(
            ["adb", "-s", serial, *args], input=payload, timeout=timeout,
            stdout=subprocess.PIPE if payload is None else subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, check=False,
        )
        require(reply.returncode == 0 and len(reply.stdout or b"") <= 1024 * 1024)
        return reply.stdout or b""
    return adb


def home():
    return owned_files.directory(ROOT, ".local", "android-probes")


@contextmanager
def scope(purpose):
    require(purpose in PACKAGES)
    try:
        with owned_files.lease(home() / (purpose + ".lock")):
            yield
    except (Invalid, owned_files.Busy, OSError, ValueError, RecursionError) as error:
        raise Refused() from error


def _installed(adb, package):
    require(adb("shell", "am", "get-current-user").strip() == b"0")
    entry = adb("shell", "pm", "list", "packages", "--user", "0", package).strip()
    # Also refuse uninstalled apps with retained data. Never adopt a sibling.
    require(adb("shell", "pm", "list", "packages", "-u", "--user", "0", package).strip() == entry)
    if not entry:
        return None
    require(entry == b"package:" + package.encode())
    raw = adb("shell", "pm", "path", "--user", "0", package)
    try:
        path = apk.installed_path(raw.decode("ascii").strip(), package)
        output = adb("shell", "toybox", "sha256sum", path)
        return apk.installed_digest(output.decode("ascii").strip(), path)
    except (Invalid, UnicodeError) as error:
        raise Refused() from error


def _trusted(adb, purpose, run=None):
    require(purpose in PACKAGES)
    package = PACKAGES[purpose]
    digest = _installed(adb, package)
    if digest is None:
        require(run is None)
        return None
    try:
        record = owned_files.read_record(home() / (digest + ".json"), 1024)
        require(type(record) is dict and record.keys() == {"tag", "sha256", "identity"})
        require(record["tag"] == TAG and record["sha256"] == digest)
        identity = apk.identity(record["identity"], package)
        require(run is None or run == identity["owner"])
        return record
    except (Invalid, ValueError, RecursionError) as error:
        raise Refused() from error


def install(adb, purpose, run, finish=None):
    require(purpose in PACKAGES and re.fullmatch(r"[a-f0-9]{32}", run))
    if finish is not None:
        require(purpose == "download" and re.fullmatch(r"[a-f0-9]{32}", finish) and finish != run)
    folder = ROOT
    for part in ("app", "build", "app", "outputs", "flutter-apk"):
        folder /= part
        require(owned_files.plain(folder, directory=True))
    # Both builds reuse app-debug.apk. Inspect, sign-check and install the
    # same private bytes even if another build replaces the public output.
    with tempfile.TemporaryDirectory(dir=home()) as stage:
        path = apk.preserve(Path(stage), folder / "app-debug.apk")
        raw = apk.script("check-android-package.ps1", "-Apk", str(path),
                         "-Worker", purpose, "-ProbeId", run, wait=60)
        try:
            identity = apk.identity(json.loads(raw, object_pairs_hook=apk.unique), PACKAGES[purpose])
        except (Invalid, ValueError) as error:
            raise Refused() from error
        require(identity["owner"] == run)
        if finish:
            previous = _trusted(adb, purpose)
            require(previous)
            interrupted_owner(adb, expected=finish, installed=previous)
        else:
            previous = preflight(adb, purpose)
        if previous:
            try:
                apk.upgrade_allowed(previous["identity"], identity)
            except Invalid as error:
                raise Refused() from error
        # Record the signed build first. A disconnect immediately after
        # installation must not strand a previously empty, authorized test.
        receipt = home() / (path.stem + ".json")
        record = {"tag": TAG, "sha256": path.stem, "identity": identity}
        if owned_files.plain(receipt):
            require(owned_files.read_record(receipt, 1024) == record)
        else:
            owned_files.atomic_record(receipt, record)
        require(apk.digest(path) == path.stem)
        require(_installed(adb, PACKAGES[purpose]) == (previous and previous["sha256"]))
        result = adb("install", "--no-streaming", "--user", "0",
                     "-r" if previous else "-R", "-t", str(path), timeout=90)
        require(result.strip().endswith(b"Success"))
        if finish:
            require(check_recovery(adb, run, owner=finish) == record)
        else:
            require(preflight(adb, purpose, run=run) == record)


# Check existence and the fixed ownership marker only. No user paths, file
# listings, installed package lists, raw library data or logs leave the device.
_PROFILE = """
set -eu
for f in files cache shared_prefs files/wasm_sources files/library.sqlite3* files/.download-probe-owner shared_prefs/nextreader_downloads.xml* shared_prefs/FlutterSharedPreferences*; do
  [ ! -L "$f" ] || exit 1
done
if [ -f files/.download-probe-owner ]; then
  [ -f files/library.sqlite3 ] && [ -d files/wasm_sources ] || exit 1
  [ "$(wc -c <files/.download-probe-owner)" -eq {length} ] || exit 1
  grep -qx '{marker}' files/.download-probe-owner || exit 1
  echo {state}
else
  for f in files/* files/.[!.]* files/..?* shared_prefs/nextreader* shared_prefs/FlutterSharedPreferences*; do
    # This framework marker can exist before a probe creates a library.
    # Keep it in place. It must not be a link or stand in for app data.
    if [ "$f" = files/profileInstalled ]; then
      [ ! -L "$f" ] && [ -f "$f" ] && [ "$(wc -c <"$f")" -eq 24 ] || exit 1
      continue
    fi
    [ ! -e "$f" ] && [ ! -L "$f" ] || exit 1
  done
  echo fresh
fi
"""


def _profile(adb, package, marker, state):
    command = _PROFILE.format(length=len(marker), marker=marker, state=state)
    return adb("shell", "-T", "run-as", package, "sh", "-c", shlex.quote(command)).strip()


def preflight(adb, purpose, run=None):
    record = _trusted(adb, purpose, run)
    if record:
        state = _profile(adb, PACKAGES[purpose], "nextreader-download-ready-1", "owned")
        require(state == b"fresh" or (purpose == "download" and state == b"owned"))
    return record


def check_recovery(adb, run=None, *, owner=None):
    record = _trusted(adb, "download", run)
    require(record)
    if owner is not None:
        require(run and owner != run and re.fullmatch("[a-f0-9]{32}", owner))
    marker = "active:" + (owner or record["identity"]["owner"])
    require(_profile(adb, DOWNLOAD_PACKAGE, marker, "active") == b"active")
    return record


def interrupted_owner(adb, expected=None, *, installed=None):
    """Revalidate both ends if a signed recovery build was itself interrupted."""
    installed = installed or _trusted(adb, "download")
    require(installed)
    identity = installed["identity"]
    if expected is not None and expected == identity["owner"]:
        require(check_recovery(adb, expected) == installed)
        return expected
    script = """
set -eu
[ ! -L files ] && [ ! -L files/.download-probe-owner ] || exit 1
[ -f files/.download-probe-owner ] && [ "$(wc -c <files/.download-probe-owner)" -eq 39 ] || exit 1
cat files/.download-probe-owner
"""
    marker = adb("shell", "-T", "run-as", DOWNLOAD_PACKAGE, "sh", "-c", shlex.quote(script))
    require(re.fullmatch(rb"active:[0-9a-f]{32}", marker))
    owner = marker[7:].decode("ascii")
    require(expected is None or expected == owner)
    if owner == identity["owner"]:
        require(check_recovery(adb, owner) == installed)
        return owner
    # Never derive trust from the marker alone. Only a signed package whose
    # local ownership proof predates a compatible upgrade can own the data.
    for path in home().glob("*.json"):
        if not re.fullmatch("[0-9a-f]{64}", path.stem):
            continue
        record = owned_files.read_record(path, 1024)
        require(type(record) is dict and record.keys() == {"tag", "sha256", "identity"})
        require(record["tag"] == TAG and record["sha256"] == path.stem)
        previous = record["identity"]
        require(type(previous) is dict)
        if previous.get("owner") == owner:
            try:
                apk.upgrade_allowed(apk.identity(previous, DOWNLOAD_PACKAGE), identity)
            except Invalid as error:
                raise Refused() from error
            require(check_recovery(adb, identity["owner"], owner=owner) == installed)
            return owner
    raise Refused()


def issue_ticket(adb, purpose, run, payload):
    require(purpose in PACKAGES)
    package = PACKAGES[purpose]
    require(re.fullmatch("[0-9a-f]{32}", run))
    require(len(payload) <= 1024 and re.fullmatch(rb"[ -~]+\n", payload))
    # The randomly named private file is created exclusively. Only the probe
    # can consume it. Credentials travel through stdin, never an argument.
    location = f"cache/{purpose}-{run}.json"
    command = (
        "set -euC; umask 077; [ ! -L cache ]; mkdir -p cache; "
        f"[ ! -L {location} ]; [ ! -e {location} ]; cat > {location}"
    )
    adb("shell", "-T", "run-as", package, "sh", "-c", shlex.quote(command), payload=payload)

    def clear_unconsumed():
        # A failed launch can leave a ticket. Remove only the exact byte-for-
        # byte file we issued. Nothing is printed or placed on the command line.
        check = f"""
set -eu
[ ! -L cache ] && [ ! -L {location} ] || exit 1
[ -e {location} ] || exit 0
[ -f {location} ] && [ "$(wc -c <{location})" -eq {len(payload)} ] || exit 1
IFS= read -r issued
[ "$(cat {location})" = "$issued" ] || exit 1
unlink {location}
"""
        adb("shell", "-T", "run-as", package, "sh", "-c", shlex.quote(check), payload=payload)

    return clear_unconsumed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--device", required=True)
    parser.add_argument("--run", required=True)
    parser.add_argument("--install", choices=PACKAGES, required=True)
    parser.add_argument("--finish")
    args = parser.parse_args()
    try:
        with scope(args.install):
            install(device(args.device), args.install, args.run, finish=args.finish)
    except (Refused, subprocess.SubprocessError):
        raise SystemExit("Signed test package, device or private scope could not be verified.") from None
