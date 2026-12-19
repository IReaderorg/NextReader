"""NUL-delimited Git metadata only. File contents never enter the selector."""
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
from typing import TYPE_CHECKING

from . import VerificationError

if TYPE_CHECKING:
    from .evidence import InputSnapshot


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


def _root_object(root: Path, expression: str | None) -> str:
    """Resolve the object and require the empty repository prefix in one Git call."""
    if expression is not None:
        raw = _git(root, "rev-parse", "--show-prefix", "--verify", "--quiet",
                   "--end-of-options", expression, allow_missing=True)
        if raw:
            match = re.fullmatch(r"\r?\n([a-f0-9]{40}(?:[a-f0-9]{24})?)\r?\n", raw)
            if not match:
                raise VerificationError("Verification requires a valid revision at the checkout root.")
            return match.group(1)
    # A missing ref (including an unborn HEAD) has no verified object output.
    if _git(root, "rev-parse", "--show-prefix").strip():
        raise VerificationError("Verification must run against the root of a Git checkout.")
    return ""


def discover(root: Path, base: str, *, snapshot: "InputSnapshot | None" = None) -> Changes:
    """An immediately preceding clean capture permits a diff of two immutable trees."""
    if not base or base.startswith("-") or any(ord(c) < 32 for c in base):
        raise VerificationError("Invalid comparison base. Use a Git revision.")
    empty = base in {"0" * 40, "0" * 64}
    tree = _root_object(root, None if empty else base + "^{tree}")
    if not tree and not empty and base != "HEAD":
        raise VerificationError("Missing comparison base. Fetch the requested Git history.")

    # capture already checked this checkout for conflicts, hidden entries,
    # staged, unstaged and untracked paths. The caller captures again on exit.
    pin = snapshot.revision if tree and snapshot is not None and snapshot.clean else None
    if pin is not None and not re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", pin):
        raise VerificationError("Invalid verification revision.")
    if not pin and _git(root, "ls-files", "-u", "-z", "--"):
        raise VerificationError("Resolve Git conflicts before selecting verification checks.")

    changes = set()
    if tree:
        statuses = dict(A="added", M="modified", D="deleted", T="typeChanged",
                        R="renamed", C="copied")
        comparisons = ((tree, pin),) if pin else (("--cached", tree), ())
        for comparison in comparisons:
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
    if not pin:
        for path in _fields(_git(root, "ls-files", "--others", "--exclude-standard", "-z", "--")):
            changes.add(("untracked", (path,)))
    names = {path for _, paths in changes for path in paths}
    return Changes(tree or "0" * 40, tuple(sorted(names)),
                   dict(Counter(status for status, _ in changes)))
