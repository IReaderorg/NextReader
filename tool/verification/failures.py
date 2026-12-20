"""Reduce test and compiler summaries to allowlisted reproduction hints."""
from pathlib import Path
import re
import subprocess

from . import VerificationError
from .changes import _fields, _git


_SUITE = re.compile(r"test/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+_test\.dart")
_LIMIT = 8192


def _lines(stream):
    # Drain even after the sample fills. Never retain a description, stack
    # trace, build error, absolute path, or arbitrarily long output line.
    partial = False
    for part in iter(lambda: stream.readline(_LIMIT), b""):
        skip = partial
        partial = not part.endswith(b"\n")
        if not skip and not partial:
            yield part.rstrip(b"\r\n")


def _failed_suites(stream, app):
    names = set()
    prefix = app.resolve().as_posix() + "/"
    summary = False
    for part in _lines(stream):
        if len(names) >= 8:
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


_ANDROID = re.compile(rb"NextReader Android failure "
                      rb"(install|launch|process|log|empty|case [1-9][0-9]{0,3}|timeout (?:0|[1-9][0-9]{0,3}))")


def android_result(argv, **options) -> tuple[int, tuple[str, ...]]:
    reason = ()
    with subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **options) as child:
        for line in _lines(child.stdout):
            if match := _ANDROID.fullmatch(line):
                reason = (match[1].decode("ascii"),)
        code = child.wait()
    return code, reason if code else ()


_PACKAGES = {"nextreader_engine": "", "nextreader_server": "server/",
             "nextreader_cli": "cli/", "nextreader_source_cli": "source_cli/",
             "nextreader_source_sdk": "source_sdk/", "nextreader_source_host": "source_host/"}
_TEST = re.compile(rb"error: test failed, to rerun pass `-p (\w+) (--lib|--test [a-z][a-z0-9_]{0,62})`")
_BUILD = re.compile(rb'error: could not compile `(\w+)` \((lib(?: test)?|test "[a-z][a-z0-9_]{0,62}")\)'
                    rb' due to \d+ previous errors?')


def cargo_result(argv, *, cwd: Path, **options) -> tuple[int, tuple[str, ...]]:
    # Do not copy a command from a failure. Only select a known package
    # and optionally a matching checked-in integration test.
    target = None
    with subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **options) as child:
        for line in _lines(child.stdout):
            match = _TEST.fullmatch(line) or _BUILD.fullmatch(line)
            if match and match[1].decode("ascii") in _PACKAGES:
                target = match.groups()
        code = child.wait()
    if not code or not target:
        return code, ()
    package, kind = (value.decode("ascii") for value in target)
    if kind == "lib test" and argv[1] == "clippy":
        return code, ("-p", package, "--tests")
    if kind in {"--lib", "lib", "lib test"}:
        return code, ("-p", package, "--lib")
    name = kind.partition(" ")[2].strip('"')
    source = f"engine/{_PACKAGES[package]}tests/{name}.rs"
    try:
        if _fields(_git(cwd.parent, "ls-files", "-z", "--", source)) == [source]:
            return code, ("-p", package, "--test", name)
    except VerificationError:
        pass
    return code, ("-p", package)
