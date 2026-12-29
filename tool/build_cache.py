"""Best-effort cleanup of old, reproducible checkout-local build products."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

from owned_files import Busy, UnsafePath, directory, lease, plain
from verification.resources import reserve
from web_build import Artifacts

DAY = 86400
LOW_SPACE = 15 * 1024**3
CARGO_TAG = b"Signature: 8a477f597d28d172789f06886806bc55"
FLUTTER_FILES = {
    ".filecache", "app.dill", "app.dill.deps", "outputs.json", "dart_plugin_registrant.dart",
    "web_plugin_registrant.dart", "main.dart", "main.dart.js", "main.dart.js.deps",
    "native_assets.json", "recorded_uses.json", "recorded_uses_js.json", "recorded_uses_wasm.json",
    "link_hooks_result.json", "build_hooks_result.json",
}


def _folder(root, *parts):
    for part in parts:
        root = root / part
        if not plain(root, directory=True):
            raise UnsafePath
    return root


def _old(path, cutoff, *, folder=False):
    return plain(path, directory=folder) and path.lstat().st_mtime < cutoff


def _remove_unit(unit, cutoff, files, folders=()):
    # Check every member before deleting anything. Unlink only those entries,
    # never recursively remove a tree that might contain new or unknown files.
    if all(_old(path, cutoff) for path in files):
        for path in files:
            path.unlink()
        for path in folders:
            path.rmdir()
        unit.rmdir()


def _incremental(unit, cutoff):
    if not _old(unit, cutoff, folder=True):
        return
    files, folders = [], []
    for path in unit.iterdir():
        if not re.fullmatch(r"s-[a-z0-9-]+(?:\.lock)?", path.name):
            return
        if path.suffix == ".lock":
            files.append(path)
            continue
        if not _old(path, cutoff, folder=True):
            return
        folders.append(path)
        for child in path.iterdir():
            if child.suffix not in (".o", ".bin", ".rmeta", ".bc"):
                return
            files.append(child)
    if any(p.name == "dep-graph.bin" for p in files):
        _remove_unit(unit, cutoff, files, folders)


def _cargo(root, cutoff):
    target = _folder(root, "engine", "target")
    tag = target / "CACHEDIR.TAG"
    if not plain(tag):
        return
    with tag.open("rb") as stream:
        if stream.readline(64).rstrip() != CARGO_TAG:
            return
    debug = _folder(target, "debug")
    with ExitStack() as locks:
        for name in (".cargo-lock", ".cargo-build-lock", ".cargo-artifact-lock"):
            if not plain(debug / name):
                raise UnsafePath
            locks.enter_context(lease(debug / name))
        if plain(debug / "incremental", directory=True):
            for unit in (debug / "incremental").iterdir():
                if re.fullmatch(r"[A-Za-z0-9_]+-[a-z0-9]{10,16}", unit.name):
                    try:
                        _incremental(unit, cutoff)
                    except (OSError, UnsafePath):
                        continue
        if plain(debug / "deps", directory=True):
            for exe in (debug / "deps").glob("*.exe"):
                if not re.fullmatch(r"[A-Za-z0-9_]+-[a-f0-9]{16}\.exe", exe.name):
                    continue
                try:
                    symbols = exe.with_suffix(".pdb")
                    if all(_old(p, cutoff) for p in (exe, symbols, exe.with_suffix(".d"))):
                        exe.unlink()
                        symbols.unlink()
                except (OSError, UnsafePath):
                    continue


def _flutter_idle():
    # Flutter can also be launched directly by an IDE outside our leases.
    if os.name == "nt":
        shell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        command = [str(shell), "-NoProfile", "-NonInteractive", "-Command",
                   "if (Get-Process -Name dart,dartaotruntime,flutter,flutter_tester "
                   "-ErrorAction SilentlyContinue) { 'busy' } else { 'idle' }"]
        return subprocess.check_output(command, stderr=subprocess.DEVNULL, timeout=5).strip() == b"idle"
    output = subprocess.check_output(["ps", "-A", "-o", "comm="], stderr=subprocess.DEVNULL, timeout=5)
    return bool(output) and not re.search(
        rb"(?m)^(?:.*/)?(?:dart|dartaotruntime|flutter|flutter_tester)$", output)


def _flutter(root, cutoff):
    cache = _folder(root, "app", ".dart_tool", "flutter_build")
    with Artifacts(root).lease():
        if not _flutter_idle():
            raise Busy
        for unit in cache.iterdir():
            if re.fullmatch(r"[0-9a-f]{32}", unit.name):
                try:
                    if not _old(unit, cutoff, folder=True):
                        continue
                    files = list(unit.iterdir())
                    if not {"app.dill", "outputs.json", ".filecache"} <= {p.name for p in files}:
                        continue
                    if all(p.name in FLUTTER_FILES or p.suffix in (".d", ".stamp") for p in files):
                        _remove_unit(unit, cutoff, files)
                except (OSError, UnsafePath):
                    continue


def maintain(root):
    """Run daily, with a separate hourly check under disk pressure."""
    for name, clean in (("cargo", _cargo), ("flutter", _flutter)):
        try:
            now = time.time()
            low = shutil.disk_usage(root).free < LOW_SPACE
            state = directory(root, ".local", "verification")
            stamp = state / (name + (".low-space" if low else ".daily"))
            # Windows can report a freshly closed file slightly ahead of the
            # process clock. Larger jumps must not postpone cleanup indefinitely.
            if plain(stamp) and -1 < now - stamp.stat().st_mtime < (3600 if low else DAY):
                continue
            with reserve(root, [name]) as acquired:
                if acquired:
                    clean(root, now - (1 if low else 7) * DAY)
                    stamp.touch()
        except (Busy, OSError, UnsafePath, subprocess.SubprocessError, KeyError):
            # A build must still work with an unavailable or busy cache.
            continue


if __name__ == "__main__":
    maintain(Path(__file__).resolve().parents[1])
