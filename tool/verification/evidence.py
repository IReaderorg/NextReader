"""Pin ordinary project inputs without writing an index or logging private paths."""
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys

from . import VerificationError
from .changes import _fields, _git

# Store only a combined digest. Never serialize the environment, command lines,
# per-path digests, device identifiers, SDK locations or untracked file names.
_ENV = (
    "PATH", "PATHEXT", "RUSTC", "RUSTFLAGS", "RUSTUP_TOOLCHAIN", "RUSTUP_HOME",
    "CARGO_HOME", "CARGO_PROFILE_DEV_DEBUG", "CARGO_BUILD_TARGET", "CARGO_TARGET_DIR",
    "CARGO_ENCODED_RUSTFLAGS", "CARGO_INCREMENTAL", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
    "CARGO_BUILD_JOBS", "CC", "CXX", "CFLAGS", "LDFLAGS", "LIBCLANG_PATH",
    "DART_DEFINES", "DART_VM_OPTIONS", "FLUTTER_ROOT", "FLUTTER_WEB_CANVASKIT_URL",
    "PUB_CACHE", "PUB_HOSTED_URL", "ANDROID_HOME", "ANDROID_SDK_ROOT",
    "GRADLE_USER_HOME", "JAVA_HOME", "LANG", "LC_ALL", "TZ", "PYTHONPATH",
)
_TOOLS = ("git", "cargo", "rustc", "dart", "flutter", "pwsh", "adb", "java")


def _digest(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def _tool(path):
    if not path:
        return None
    item = Path(path).resolve()
    info = item.stat()
    return [str(item), info.st_size, info.st_mtime_ns]


def environment():
    return _digest({
        "version": 1, "platform": sys.platform, "python": sys.version,
        "executable": _tool(sys.executable),
        "tools": {name: _tool(shutil.which(name)) for name in _TOOLS},
        "settings": {key: os.environ.get(key) for key in _ENV},
    })


def recipe(steps):
    return _digest([step.describe() for step in steps])


@dataclass(frozen=True)
class InputSnapshot:
    revision: str
    input_digest: str
    environment_digest: str
    clean: bool

    def report(self, end):
        return {"version": 1, "revision": self.revision, "inputDigest": self.input_digest,
                "environmentDigest": self.environment_digest, "clean": self.clean,
                "unchanged": self == end}


def _regular_delta(root, name):
    """Only regular files below the checkout can contribute local changes."""
    relative = Path(name)
    if relative.is_absolute() or relative.drive or ".." in relative.parts or not relative.parts:
        raise VerificationError("Verification input is outside the working tree.")
    current = root
    for part in relative.parts:
        current = current / part
        try:
            meta = current.lstat()
        except FileNotFoundError:
            return "missing"
        if stat.S_ISLNK(meta.st_mode) or (
            getattr(meta, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
        ):
            raise VerificationError("A changed verification input is a link. Review the checkout.")
    if not stat.S_ISREG(meta.st_mode):
        raise VerificationError("Cannot verify a non-file input.")
    if relative.name.startswith("frb_generated"):
        # The bridge generator owns these files. Observe replacement without
        # opening generated sources. Dirty trees never qualify for reuse.
        return ("frb", meta.st_size, meta.st_mtime_ns, meta.st_ctime_ns)
    with current.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def capture(root: Path) -> InputSnapshot:
    if _git(root, "rev-parse", "--show-prefix").strip():
        raise VerificationError("Evidence requires the root of a Git checkout.")
    revision = _git(root, "rev-parse", "--verify", "--quiet", "HEAD",
                    allow_missing=True).strip() or "0" * 40
    if not re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", revision):
        raise VerificationError("Cannot resolve the verification revision.")
    entries = _fields(_git(root, "ls-files", "-v", "--stage", "-z", "--"))
    if any(not entry.startswith(("H 100644 ", "H 100755 ")) or
           not entry.partition("\t")[0].endswith(" 0") for entry in entries):
        raise VerificationError("Check hidden, unmerged, linked or sparse verification inputs.")
    # Git object IDs include every staged file. Compute a content signature
    # for the remaining worktree edits including new, moved and deleted files.
    status = _fields(_git(root, "status", "--porcelain=v1", "--no-renames",
                          "--untracked-files=all", "-z", "--"))
    deltas = []
    for row in sorted(status):
        if len(row) <= 3 or row[2] != " ":
            raise VerificationError("Incomplete status while pinning a verification revision.")
        deltas.append((row, _regular_delta(root, row[3:])))
    digest = _digest([1, entries, deltas])
    return InputSnapshot(revision, digest, environment(), not status and bool(entries))
