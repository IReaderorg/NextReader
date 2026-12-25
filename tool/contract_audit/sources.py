"""Read bounded project-owned text. Historical inputs come from plain Git blobs."""
import os
from pathlib import Path
import re
import subprocess

from . import API, APP, BRIDGE, DART, ENGINE, GENERATOR, RPC, STAMP

if __package__.startswith("tool."):
    from ..owned_files import plain
else:
    from owned_files import plain


_SINGLE = (API, APP, BRIDGE, DART, ENGINE, GENERATOR, RPC, STAMP)
_RUST = ("engine/src/domain", "engine/src/data", "engine/server/src/rpc")
_CALLERS = ("engine/cli/src", "engine/cli/tests", "engine/tests", "engine/server/tests",
            "app/lib", "app/test", "app/integration_test")
_MAX_FILE = 2 * 1024 * 1024
_MAX_TOTAL = 64 * 1024 * 1024
_SAFE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}")
_SKIP = {"generated", "wire_models.dart", "preview", "fixtures", "target", "build"}


def _owned(name):
    name = name.casefold()
    return (_SAFE.fullmatch(name) and name not in _SKIP
            and not name.startswith("frb_generated")
            and not name.endswith((".g.dart", ".freezed.dart")))


def owned_path(name):
    """Check all segments of a project-relative source path."""
    return all(_owned(part) for part in name.split("/"))


def _paths(folder, suffix, recursive, depth=0):
    if depth > 16:
        raise ValueError("Too many subdirectories")
    for path in sorted(folder.iterdir()):
        if not _owned(path.name) or path.name == "l10n":
            continue
        if path.suffix == suffix:
            yield path
        elif recursive and not path.suffix and path.is_dir() and plain(path, directory=True):
            yield from _paths(path, suffix, True, depth+1)


def _parents(root, name):
    for part in name.split("/")[:-1]:
        root /= part
        if not plain(root, directory=True):
            return False
    return True


def _files(root, callers):
    yield from _SINGLE
    for folder in _RUST + (_CALLERS if callers else ()):
        if _parents(root, folder) and plain(root / folder, directory=True):
            extension = ".dart" if folder.startswith("app/") else ".rs"
            for path in _paths(root / folder, extension, folder != "engine/src/data"):
                yield path.relative_to(root).as_posix()


def current(root: Path, *, callers=True):
    """Never follow generated output, including during freshness checks."""
    return read_files(root, _files(root, callers))


def read_files(root: Path, paths):
    """Read allowlisted repository-relative POSIX names within one shared budget."""
    result = {}
    remaining = _MAX_TOTAL
    parents = set()
    for name in paths:
        if name in result or not owned_path(name):
            continue
        parent = name.rpartition("/")[0]
        if parent not in parents:
            if not _parents(root, name):
                continue
            parents.add(parent)
        path = root / name
        if not plain(path):
            continue
        if len(result) >= 5000 or path.stat().st_size > min(_MAX_FILE, remaining):
            raise ValueError("Source budget exceeded")
        with path.open("rb") as handle:
            data = handle.read(min(_MAX_FILE, remaining)+1)
        if len(data) > min(_MAX_FILE, remaining):
            raise ValueError("Source budget exceeded")
        remaining -= len(data)
        result[name] = data.decode("utf-8-sig").replace("\r\n", "\n")
    return result


def valid_base(base):
    """Allow an ordinary branch, tree or commit followed by numeric ancestry selectors."""
    if not isinstance(base, str) or not 1 <= len(base) <= 255 or ".." in base:
        return False
    match = re.fullmatch(r"([a-zA-Z0-9_][a-zA-Z0-9_./-]*)(?:[~^][0-9]{0,6})*", base)
    return bool(match and all(part and not part.startswith((".", "-"))
                              and not part.endswith((".", ".lock")) for part in match[1].split("/")))


def _git_program(root):
    # The isolated CLI supplies one approved PATH entry. A direct tool
    # invocation may inherit relative entries or a caller-local git.exe.
    name = "git.exe" if os.name == "nt" else "git"
    caller = Path.cwd().resolve()
    for folder in os.get_exec_path()[:128]:
        if not Path(folder).is_absolute():
            continue
        try:
            path = (Path(folder) / name).resolve(strict=True)
        except (OSError, RuntimeError):
            continue
        if (path.parent != caller and not path.is_relative_to(root)
                and path.is_file() and os.access(path, os.X_OK)):
            return path
    raise FileNotFoundError("Git unavailable")


def git(root, *args, data=b""):
    root = root.resolve()
    program = _git_program(root)
    env = dict(PATH=str(program.parent), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               GIT_CEILING_DIRECTORIES=str(root.parent), GIT_TERMINAL_PROMPT="0",
               GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="")
    if os.name == "nt" and "SystemRoot" in os.environ:
        env["SystemRoot"] = os.environ["SystemRoot"]
    result = subprocess.run(
        [str(program), "--no-optional-locks", "-c", "core.hooksPath=" + os.devnull,
         "-c", "core.fsmonitor=false", *args], cwd=root, env=env, input=data, timeout=25,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True,
    ).stdout
    if len(result) > (_MAX_TOTAL + 512 * 1024 if data else 4 * 1024 * 1024):
        raise ValueError("Oversized history")
    return result


def comparison_tree(root: Path, base: str, *, unborn=False):
    """Pin one local tree for all comparisons, without inheriting Git overrides."""
    if not valid_base(base):
        raise ValueError("Invalid comparison base")
    if base in {"0"*40, "0"*64}:
        return None
    try:
        tree = git(root, "rev-parse", "--quiet", "--verify", "--end-of-options",
                   base+"^{tree}").strip()
    except subprocess.CalledProcessError as error:
        if unborn and base == "HEAD" and error.returncode == 1:
            return None
        raise
    if not re.fullmatch(rb"[0-9a-f]{40}(?:[0-9a-f]{24})?", tree):
        raise ValueError("Invalid comparison tree")
    return tree.decode("ascii")


def historical(root: Path, base: str):
    """Resolve the base first. Request only allowlisted blob IDs, without filters."""
    tree = comparison_tree(root, base)
    if tree is None:
        return {}
    entries = git(root, "ls-tree", "-r", "-l", "-z", tree, "--", API, DART, GENERATOR, RPC, *_RUST)
    def included(entry):
        path = entry.partition(b"\t")[2]
        return (path in (DART.encode(), GENERATOR.encode()) or path.endswith(b".rs")
                and (not path.startswith(b"engine/src/data/") or path.count(b"/") == 3))
    return historical_blobs(root, b"\0".join(e for e in entries.split(b"\0") if included(e)))


def historical_blobs(root: Path, entries: bytes):
    """Read preselected NUL-delimited git ls-tree -r -l -z entries without filters."""
    selected = []
    remaining = _MAX_TOTAL
    for entry in entries.split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        path = name.decode("utf-8", "surrogateescape")
        if not owned_path(path):
            continue
        mode, kind, oid, size = meta.split()
        if (mode not in (b"100644", b"100755") or kind != b"blob" or not size.isdigit()
                or not re.fullmatch(rb"[0-9a-f]{40}(?:[0-9a-f]{24})?", oid)):
            raise ValueError("Expected plain source")
        if int(size) > min(_MAX_FILE, remaining) or len(selected) >= 5000:
            raise ValueError("Source budget exceeded")
        selected.append((path, oid, int(size)))
        remaining -= int(size)

    if not selected:
        return {}
    blobs = git(root, "cat-file", "--batch", data=b"".join(oid+b"\n" for _, oid, _ in selected))
    start = 0
    result = {}
    for path, oid, length in selected:
        end = blobs.index(b"\n", start)
        if blobs[start:end].split() != [oid, b"blob", str(length).encode()]:
            raise ValueError("Incomplete source")
        result[path] = blobs[end+1:end+1+length].decode("utf-8-sig").replace("\r\n", "\n")
        start = end+length+2
    if start != len(blobs):
        raise ValueError("Unexpected Git result")
    return result
