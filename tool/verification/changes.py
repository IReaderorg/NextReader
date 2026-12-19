"""NUL-delimited Git metadata only. File contents never enter the selector."""
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess

from . import VerificationError


@dataclass(frozen=True)
class Changes:
    base: str
    paths: tuple[str, ...]
    counts: dict[str, int]


def _git(root: Path, *args: str, allow_missing=False) -> str:
    try:
        result = subprocess.run(
            ["git", "--no-optional-locks", *args], cwd=root,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=60, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise VerificationError("Git unavailable or timed out. Check the checkout and retry.") from error
    if allow_missing and result.returncode == 1:
        return ""
    if result.returncode:
        raise VerificationError("Cannot inspect the Git checkout. Check history and repository access.")
    return result.stdout.decode("utf-8", errors="surrogateescape")


def _fields(raw):
    if not raw:
        return []
    if not raw.endswith("\0"):
        raise VerificationError("Incomplete Git output. Refresh the checkout and retry.")
    return raw[:-1].split("\0")


def discover(root: Path, base: str) -> Changes:
    """Include the index and worktree separately, even if they undo one another."""
    if not base or base.startswith("-") or any(ord(c) < 32 for c in base):
        raise VerificationError("Invalid comparison base. Use a Git revision.")
    if _git(root, "rev-parse", "--show-prefix").strip():
        raise VerificationError("Verification must run against the root of a Git checkout.")
    if _git(root, "ls-files", "-u", "-z", "--"):
        raise VerificationError("Resolve Git conflicts before selecting verification checks.")
    empty = base in {"0" * 40, "0" * 64}
    tree = "" if empty else _git(
        root, "rev-parse", "--verify", "--quiet", "--end-of-options", base + "^{tree}",
        allow_missing=True,
    ).strip()
    if not tree and not empty and base != "HEAD":
        raise VerificationError("Missing comparison base. Fetch the requested Git history.")
    if tree and not re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", tree):
        raise VerificationError("Invalid comparison tree. Check the Git checkout.")

    changes = set()
    if tree:
        statuses = dict(A="added", M="modified", D="deleted", T="typeChanged",
                        R="renamed", C="copied")
        for comparison in (("--cached", tree), ()):
            fields = iter(_fields(_git(
                root, "diff", "--no-ext-diff", "--no-textconv", "--find-renames=40%",
                "--name-status", "-z", *comparison, "--",
            )))
            for entry in fields:
                status = entry[:1]
                if status not in statuses:
                    raise VerificationError("Unresolved Git changes. Check the index and retry.")
                try:
                    paths = (next(fields), next(fields)) if status in "RC" else (next(fields),)
                except StopIteration as error:
                    raise VerificationError("Incomplete Git status. Refresh the checkout and retry.") from error
                changes.add((statuses[status], paths))
    else:
        for path in _fields(_git(root, "ls-files", "--cached", "-z", "--")):
            changes.add(("added", (path,)))
    for path in _fields(_git(root, "ls-files", "--others", "--exclude-standard", "-z", "--")):
        changes.add(("untracked", (path,)))
    names = {path for _, paths in changes for path in paths}
    return Changes(tree or "0" * 40, tuple(sorted(names)),
                   dict(Counter(status for status, _ in changes)))
