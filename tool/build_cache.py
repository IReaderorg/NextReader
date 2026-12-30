"""Best-effort cleanup of old, reproducible checkout-local and temp build products."""
from contextlib import ExitStack
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import time

from owned_files import Busy, UnsafePath, directory, lease, plain
from verification.resources import reserve
from web_build import Artifacts

DAY = 86400
LOW_SPACE = 35 * 1024**3
CARGO_TAG = b"Signature: 8a477f597d28d172789f06886806bc55"
FLUTTER_FILES = {
    ".filecache", "app.dill", "app.dill.deps", "outputs.json", "dart_plugin_registrant.dart",
    "web_plugin_registrant.dart", "main.dart", "main.dart.js", "main.dart.js.deps",
    "native_assets.json", "recorded_uses.json", "recorded_uses_js.json", "recorded_uses_wasm.json",
    "link_hooks_result.json", "build_hooks_result.json",
}
_DEPS_HASHED = re.compile(r"[A-Za-z0-9_]+-[a-f0-9]{16}\.(?:rlib|rmeta|dll|lib|exp|d)")
_CACHE_DILL = re.compile(r"[0-9a-f]{32}\.cache\.dill(?:\.track\.dill)?")
_FRB_TEMP = re.compile(r"frb_native_assets_[0-9a-f]{8}")
_FLUTTER_TEMP = re.compile(r"flutter_tools\.[0-9a-f]{7,8}")
_IDE_DART_IDLE = re.compile(
    r"(?:tooling-daemon|language-server|analysis_server|devtools|"
    r"flutter_tools\.snapshot[\"']?\s+[\"']?daemon\b)",
    re.IGNORECASE,
)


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


def _has_cargo_tag(folder):
    tag = folder / "CACHEDIR.TAG"
    if not plain(tag):
        return False
    with tag.open("rb") as stream:
        return stream.readline(64).rstrip() == CARGO_TAG


def _collect_old_tree(unit, cutoff):
    """Collect plain files and subdirectories bottom-up only if every member is old."""
    if not _old(unit, cutoff, folder=True):
        return None
    files, folders = [], []
    stack = [unit]
    while stack:
        current = stack.pop()
        for child in current.iterdir():
            meta = child.lstat()
            if getattr(meta, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                raise UnsafePath
            if stat.S_ISDIR(meta.st_mode):
                if not _old(child, cutoff, folder=True):
                    return None
                folders.append(child)
                stack.append(child)
            else:
                if not _old(child, cutoff):
                    return None
                files.append(child)
    folders.reverse()
    return files, folders


def _remove_old_tree(unit, cutoff):
    collected = _collect_old_tree(unit, cutoff)
    if collected is None:
        return
    files, folders = collected
    for path in files:
        path.unlink()
    for path in folders:
        path.rmdir()
    unit.rmdir()


def _prune_frb_temp(temp_dir, cutoff):
    if not plain(temp_dir, directory=True):
        return
    for unit in temp_dir.iterdir():
        if not _FRB_TEMP.fullmatch(unit.name):
            continue
        try:
            if not _old(unit, cutoff, folder=True):
                continue
            if not (_has_cargo_tag(unit) or (plain(unit / "target", directory=True) and _has_cargo_tag(unit / "target"))):
                continue
            _remove_old_tree(unit, cutoff)
        except (OSError, UnsafePath):
            continue


def _cargo(root, cutoff, *, temp_dir=None):
    if temp_dir is not None:
        _prune_frb_temp(temp_dir, cutoff)
    try:
        target = _folder(root, "engine", "target")
    except UnsafePath:
        return
    if not _has_cargo_tag(target):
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
            deps = debug / "deps"
            for exe in deps.glob("*.exe"):
                if not re.fullmatch(r"[A-Za-z0-9_]+-[a-f0-9]{16}\.exe", exe.name):
                    continue
                try:
                    symbols = exe.with_suffix(".pdb")
                    if all(_old(p, cutoff) for p in (exe, symbols, exe.with_suffix(".d"))):
                        exe.unlink()
                        symbols.unlink()
                except (OSError, UnsafePath):
                    continue
            for item in deps.iterdir():
                if not _DEPS_HASHED.fullmatch(item.name):
                    continue
                if item.suffix == ".d" and item.with_suffix(".exe").exists():
                    continue
                try:
                    if _old(item, cutoff):
                        item.unlink()
                except (OSError, UnsafePath):
                    continue


def _flutter_idle():
    # Flutter can also be launched directly by an IDE outside our leases.
    # Ignore long-lived IDE background servers (analysis/LSP/tooling/devtools/daemon).
    if os.name == "nt":
        shell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        command = [
            str(shell), "-NoProfile", "-NonInteractive", "-Command",
            "$procs = Get-CimInstance Win32_Process -Filter "
            "\"Name='dart.exe' OR Name='dartaotruntime.exe' OR Name='flutter.exe' OR Name='flutter_tester.exe'\" "
            "-ErrorAction SilentlyContinue; "
            "$busy = $procs | Where-Object { "
            "$_.Name -in @('flutter.exe','flutter_tester.exe') -or "
            "!$_.CommandLine -or "
            "$_.CommandLine -notmatch 'tooling-daemon|language-server|analysis_server|devtools|flutter_tools\\.snapshot[\"'']?\\s+[\"'']?daemon\\b' "
            "}; "
            "if ($busy) { 'busy' } else { 'idle' }",
        ]
        return subprocess.check_output(command, stderr=subprocess.DEVNULL, timeout=5).strip() == b"idle"
    output = subprocess.check_output(["ps", "-A", "-o", "comm=,args="], stderr=subprocess.DEVNULL, timeout=5)
    for line in output.decode("utf-8", "ignore").splitlines():
        parts = line.strip().split(None, 1)
        if not parts:
            continue
        comm = Path(parts[0]).name
        args = parts[1] if len(parts) > 1 else ""
        if comm in ("flutter", "flutter_tester"):
            return False
        if comm in ("dart", "dartaotruntime") and (not args or not _IDE_DART_IDLE.search(args)):
            return False
    return True


def _prune_flutter_temp(temp_dir, cutoff):
    if not plain(temp_dir, directory=True):
        return
    for unit in temp_dir.iterdir():
        if not _FLUTTER_TEMP.fullmatch(unit.name):
            continue
        try:
            _remove_old_tree(unit, cutoff)
        except (OSError, UnsafePath):
            continue


def _flutter(root, cutoff, *, temp_dir=None):
    with Artifacts(root).lease():
        if not _flutter_idle():
            raise Busy
        try:
            cache = _folder(root, "app", ".dart_tool", "flutter_build")
        except UnsafePath:
            cache = None
        if cache is not None:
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
        build_dir = root / "app" / "build"
        if plain(build_dir, directory=True):
            for item in build_dir.iterdir():
                if not _CACHE_DILL.fullmatch(item.name):
                    continue
                try:
                    if _old(item, cutoff):
                        item.unlink()
                except (OSError, UnsafePath):
                    continue
        if temp_dir is not None:
            _prune_flutter_temp(temp_dir, cutoff)


def _default_temp_dir(root):
    # Skip host-global temp pruning when running against disposable test fixtures inside temp.
    temp_root = Path(tempfile.gettempdir()).resolve()
    try:
        if Path(root).resolve().is_relative_to(temp_root):
            return None
    except (OSError, ValueError):
        return None
    return temp_root


def maintain(root, *, temp_dir=None):
    """Run daily, with a separate hourly check under disk pressure."""
    resolved_temp = _default_temp_dir(root) if temp_dir is None else Path(temp_dir)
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
                    clean(root, now - (1 if low else 7) * DAY, temp_dir=resolved_temp)
                    stamp.touch()
        except (Busy, OSError, UnsafePath, subprocess.SubprocessError, KeyError):
            # A build must still work with an unavailable or busy cache.
            continue


if __name__ == "__main__":
    maintain(Path(__file__).resolve().parents[1])
