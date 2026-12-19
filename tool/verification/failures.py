"""Reduce Flutter's expanded reporter to allowlisted reproduction hints."""
from pathlib import Path
import re
import subprocess

from . import VerificationError
from .changes import _fields, _git


_SUITE = re.compile(r"test/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+_test\.dart")
_LIMIT = 8192


def _failed_suites(stream, app):
    # Drain even after the sample fills. Never retain a description, stack
    # trace, build error, absolute path, or arbitrarily long output line.
    names = set()
    prefix = app.resolve().as_posix() + "/"
    summary = False
    partial = False
    for part in iter(lambda: stream.readline(_LIMIT), b""):
        skip = partial
        partial = not part.endswith(b"\n")
        if skip or partial or len(names) >= 8:
            continue
        if part.rstrip() == b"Failing tests:":
            summary = True
        elif summary and part.startswith(b"  "):
            path, separator, _ = part[2:].decode("utf-8", "replace").partition(": ")
            relative = path.replace("\\", "/").removeprefix(prefix)
            if separator and len(relative) <= 180 and _SUITE.fullmatch(relative):
                names.add(relative)
    return names


def flutter_result(argv, *, cwd: Path, **options) -> tuple[int, tuple[str, ...]]:
    with subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **options) as child:
        names = _failed_suites(child.stdout, cwd)
        code = child.wait()
    if not code or not names:
        return code, ()
    try:
        # Never echo an arbitrary file name from a build or untracked test.
        paths = _fields(_git(cwd.parent, "ls-files", "-z", "--", "app/test/"))
        tracked = {p.removeprefix("app/") for p in paths}
        return code, tuple(sorted(names.intersection(tracked)))
    except VerificationError:
        return code, ()
