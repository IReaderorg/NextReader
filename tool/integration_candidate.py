"""Temporary Git object store for the queue. No writes in the source Git directory."""
from contextlib import contextmanager
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import time

from owned_files import UnsafePath, directory, plain
from workspaces import RESERVED


class CandidateError(Exception):
    """Stable queue code only. Git diagnostics can contain paths and private subjects."""


def oid(value, length=None):
    return (isinstance(value, str) and len(value) in (40, 64)
            and (length is None or len(value) == length)
            and bool(re.fullmatch(r"[a-f0-9]+", value)) and bool(value.strip("0")))


def _git(root, *args, allow_one=False, data=None, source=None, output=subprocess.PIPE):
    # Never inherit GIT_DIR, hooks, external object stores or URL rewrites.
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ALLOW_PROTOCOL="file",
               GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1")
    for role in ("AUTHOR", "COMMITTER"):
        env.update({f"GIT_{role}_NAME": "NextReader Queue",
                    f"GIT_{role}_EMAIL": "queue@example.invalid",
                    f"GIT_{role}_DATE": "2000-01-01T00:00:00Z"})
    try:
        proc = subprocess.run(
            ["git", "--no-optional-locks", "-c", "core.hooksPath=" + os.devnull,
             "-c", "core.fsmonitor=false", "-c", "core.longpaths=true", *args],
            cwd=root, env=env, shell=False, input=data,
            stdin=(source or subprocess.DEVNULL) if data is None else None,
            stdout=output, stderr=subprocess.DEVNULL, check=False, timeout=60,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise CandidateError("gitUnavailable") from error
    if allow_one and proc.returncode == 1:
        return None
    if proc.returncode or (proc.stdout and len(proc.stdout) > 4 * 1024 * 1024):
        raise CandidateError("gitFailed")
    try:
        return (proc.stdout or b"").decode("utf-8").rstrip("\n")
    except UnicodeError as error:
        raise CandidateError("unsupportedPath") from error


def require_private_state(root):
    if (_git(root, "check-ignore", "-q", "--", ".local/queue/run-owned/", allow_one=True) is None
            or _git(root, "ls-files", "-z", "--", ".local/queue")):
        raise CandidateError("stateNotPrivate")


def changes(root, base, head):
    """Full commit IDs only. Include both halves of renames in the ownership check."""
    if not oid(base) or not oid(head, len(base)):
        raise CandidateError("badRevision")
    for ref in (base, head):
        if _git(root, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}") != ref:
            raise CandidateError("badRevision")
    if _git(root, "merge-base", "--is-ancestor", base, head, allow_one=True) is None:
        raise CandidateError("unrelated")
    raw = _git(root, "diff", "--no-ext-diff", "--no-textconv", "--no-renames",
               "--raw", "-z", base, head, "--")
    if not raw or not raw.endswith("\0"):
        raise CandidateError("empty")
    entries = raw[:-1].split("\0")
    # --no-renames guarantees one raw mode record and one path per change.
    if len(entries) % 2 or len(entries) > 40_000:
        raise CandidateError("treeLimit")
    for record in entries[::2]:
        fields = record.split()
        if len(fields) != 5 or fields[1] not in ("000000", "100644", "100755"):
            raise CandidateError("unsafeTree")
    return entries[1::2]


def _safe_tree(repo, revision):
    # Include directories so a case-only directory alias cannot be assembled
    # onto a case-insensitive filesystem. No symlinks, gitlinks or special files.
    raw = _git(repo, "ls-tree", "-r", "-t", "-z", "-l", revision)
    paths = set()
    size = 0
    for entry in raw.rstrip("\0").split("\0"):
        meta, _, path = entry.partition("\t")
        fields = meta.split()
        if (len(fields) != 4 or fields[0] not in {"100644", "100755", "040000"}
                or not path or path.casefold() in paths
                or any(c in path for c in "\\:") or any(ord(c) < 32 for c in path)
                or any(part.lower() in ("", ".", "..", ".git", ".local")
                       or RESERVED.fullmatch(part.split(".")[0]) or part.endswith((".", " "))
                       for part in path.split("/"))):
            raise CandidateError("unsafeTree")
        paths.add(path.casefold())
        if fields[0] != "040000":
            size += int(fields[3])
        if size > 512 * 1024 * 1024 or len(paths) > 20_000:
            raise CandidateError("treeLimit")


def _remove_readonly(operation, path, error):
    if (os.name != "nt" or operation not in (os.unlink, os.remove)
            or not isinstance(error[1], PermissionError) or not plain(Path(path))):
        raise error[1]
    # Git marks private pack files read-only on Windows.
    os.chmod(path, stat.S_IWRITE)
    os.unlink(path)


@contextmanager
def _scratch(parent):
    if not plain(parent, directory=True):
        raise UnsafePath
    root = Path(tempfile.mkdtemp(prefix="run-", dir=parent))
    original = root.stat()
    try:
        yield root
    finally:
        if (not plain(root, directory=True) or root.resolve() != root
                or not os.path.samestat(original, root.stat())):
            raise UnsafePath
        # Only the private, freshly allocated directory may be discarded.
        shutil.rmtree(root, onerror=_remove_readonly)


@contextmanager
def _environment(work, target):
    # Keep SDK caches. Never inherit a profile, live Git index or shared build output.
    temp = str(directory(work, "tmp"))
    owned = dict(TMP=temp, TEMP=temp, TMPDIR=temp, CARGO_TARGET_DIR=str(target),
                 NEXTREADER_DATA_DIR=str(directory(work, "reader")),
                 NEXTREADER_DEV_HOME=str(directory(work, "home")))
    keys = set(owned) | {"ANDROID_SERIAL"}
    keys.update(k for k in os.environ if k.startswith(("GIT_", "NEXTREADER_")))
    saved = {k: os.environ.pop(k) for k in keys if k in os.environ}
    try:
        os.environ.update(owned)
        yield
    finally:
        for key in keys:
            os.environ.pop(key, None)
        os.environ.update(saved)


class Candidates:
    def __init__(self, source, root, base, heads):
        self.repo = directory(root, "repo")
        self.target = directory(root, "target")
        self.size = len(base)
        self.previous_end_ns = 0
        algorithm = "sha1" if self.size == 40 else "sha256"
        _git(self.repo, "init", "--quiet", "--bare", "--template=", "--object-format=" + algorithm)
        # Transfer only the pinned local histories. No upload-pack shell,
        # remote, shared index, hard links, alternates or source registrations.
        refs = "\n".join([base, *heads]) + "\n"
        with tempfile.TemporaryFile(dir=root) as packed:
            _git(source, "pack-objects", "--revs", "--stdout", "--quiet", "--threads=1",
                 "--window-memory=32m", data=refs.encode("ascii"), output=packed)
            if packed.tell() > 512 * 1024 * 1024:
                raise CandidateError("historyLimit")
            packed.seek(0)
            _git(self.repo, "index-pack", "--stdin", "--threads=1", source=packed)

    def merge(self, accepted, head, base):
        if accepted == base:
            return head
        # Apply the reviewed change against its declared base. Two tasks can
        # share a newer ancestor while each reverts the other's changes.
        # Ownership is file-based. A three-tree merge in this private index
        # can combine disjoint paths without applying content or rename heuristics.
        _git(self.repo, "read-tree", "-i", "--reset", accepted)
        _git(self.repo, "read-tree", "-i", "-m", "--aggressive", base, accepted, head)
        if _git(self.repo, "ls-files", "-u", "-z"):
            return None
        tree = _git(self.repo, "write-tree")
        if not oid(tree, self.size):
            raise CandidateError("mergeFailed")
        candidate = _git(self.repo, "commit-tree", tree, "-p", accepted, "-p", head,
                         "-m", "Temporary NextReader integration")
        if not oid(candidate, self.size):
            raise CandidateError("mergeFailed")
        return candidate

    @contextmanager
    def checkout(self, revision):
        _safe_tree(self.repo, revision)
        with _scratch(self.repo.parent) as work:
            # Cargo uses source mtimes for workspace units. A coarse or frozen
            # clock cannot prove these checkouts are newer than prior artifacts.
            if work.stat().st_mtime_ns > self.previous_end_ns:
                target = self.target
                if not plain(target, directory=True):
                    raise UnsafePath
            else:
                target = directory(work, "target")
            checkout = work / "src"
            _git(self.repo, "worktree", "add", "--quiet", "--detach", str(checkout), revision)
            tree = _git(checkout, "rev-parse", "--verify", "HEAD^{tree}")
            if not oid(tree, self.size):
                raise CandidateError("badRevision")
            with _environment(work, target):
                yield checkout, tree
            self.previous_end_ns = max(time.time_ns(), self.previous_end_ns)


@contextmanager
def temporary(source, state, base, heads):
    with _scratch(state) as root:
        yield Candidates(source, root, base, heads)
