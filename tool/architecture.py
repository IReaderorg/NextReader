"""Check new Flutter dependencies and direct UI literals against a Git base.

Run python tool/architecture.py before committing, or pass --base <ref> to
review a branch. The full-tree architecture tests remain in app/test.
"""
import argparse
from collections import Counter
from pathlib import Path
import posixpath
import re
import subprocess
from typing import NamedTuple


# Keep generated sources out of both Git comparisons and working-tree reads.
PATHS = (
    ":(top,glob)app/lib/**/*.dart",
    ":(top,exclude,glob)app/lib/bridge/**",
    ":(top,exclude,glob)app/lib/**/generated/**",
    ":(top,exclude,glob)app/lib/**/frb_generated*.dart",
    ":(top,exclude,glob)app/lib/**/*.g.dart",
    ":(top,exclude,glob)app/lib/l10n/**",
)
UI_PACKAGES = {"flutter", "material_ui", "characters", "collection", "meta"}
IO = {"dart:io", "dart:ffi", "dart:html", "dart:js", "dart:js_util",
      "dart:js_interop", "dart:js_interop_unsafe"}
LABELS = {"tooltip", "labelText", "hintText", "helperText", "errorText",
          "semanticLabel", "semanticsLabel", "barrierLabel", "confirmText", "cancelText"}
# Generic names such as 'title' can also be book data. Restrict them to known
# controls instead of searching all strings, test data, or log messages.
CONTROLS = {
    "Text": {""}, "SelectableText": {""}, "MetadataLabel": {""},
    "TextSpan": {"text"}, "Tab": {"text"}, "Tooltip": {"message"},
    "Semantics": {"label", "hint", "value", "increasedValue", "decreasedValue"},
    "NavigationDestination": {"label"}, "BottomNavigationBarItem": {"label"},
    "EmptyPanel": {"title", "message"}, "ActionTile": {"title", "subtitle"},
    "HomeToolbar": {"", "hint"}, "SectionHeader": {""},
}


class Token(NamedTuple):
    name: str
    start: int
    literal: str | None = None


LEXEME = re.compile(r"""//[^\n]*|/\*|(?P<quote>r?(?:'''|\"\"\"|'|"))|[\w$]+|\S""")
COMMENT = re.compile(r"/\*|\*/")
VARIABLE = re.compile(r"\\(?:u\{\w+\}|u\w{4}|x\w{2}|.)|\$\w+")


def tokens(text):
    """Read Dart tokens relevant to directives and direct widget arguments."""
    cursor = 0

    def read_string(quote):
        nonlocal cursor
        raw = quote.startswith("r")
        delimiter = quote.removeprefix("r")
        pieces = []
        while cursor < len(text):
            if text.startswith(delimiter, cursor):
                cursor += len(delimiter)
                break
            if not raw and text.startswith("${", cursor):
                cursor += 2
                depth = 1
                while depth and (item := read()):
                    depth += (item.name == "{") - (item.name == "}")
            elif not raw and (skip := VARIABLE.match(text, cursor)):
                cursor = skip.end()
            else:
                pieces.append(text[cursor])
                cursor += 1
        return "".join(pieces)

    def read():
        nonlocal cursor
        while match := LEXEME.search(text, cursor):
            cursor = match.end()
            name = match.group()
            if name.startswith("//"):
                continue
            if name == "/*":
                depth = 1
                while depth and (part := COMMENT.search(text, cursor)):
                    depth += 1 if part.group() == "/*" else -1
                    cursor = part.end()
                continue
            if match.group("quote"):
                return Token("", match.start(), read_string(name))
            return Token(name, match.start())

    while token := read():
        yield token


def forbidden(path, target, domain):
    if target.startswith("dart:"):
        return target in IO or (domain and target == "dart:ui")
    if target.startswith("package:nextreader/"):
        local = "app/lib/" + target.removeprefix("package:nextreader/")
    elif target.startswith("package:"):
        package = target.removeprefix("package:").split("/", 1)[0]
        return domain or package not in UI_PACKAGES
    else:
        local = posixpath.join(posixpath.dirname(path), target)
    local = posixpath.normpath(local)
    return "/bridge/" in local or "/data/" in local or (domain and "/domain/" not in local)


class Finding(NamedTuple):
    line: int
    rule: str
    key: str


def findings(path, text):
    if "/data/" in path or path.startswith("app/lib/platform/"):
        return []
    domain = "/domain/" in path
    source = tokens(text)
    if not domain and not (
        "/presentation/" in path or "/design/" in path or path == "app/lib/app.dart"
        or path.endswith(("_screen.dart", "_page.dart", "_sheet.dart", "_widget.dart"))
    ):
        # Some screens live directly under a feature, alongside its services.
        source = list(source)
        if not any(item.name in {"StatelessWidget", "StatefulWidget"} for item in source):
            return []
    result = []
    calls = []
    directive = False
    before = previous = ""
    for token in source:
        name = token.name
        if name in ("import", "export"):
            directive = True
        elif name == ";":
            directive = False
        elif name in ("(", "[", "{"):
            control = previous if name == "(" else ""
            calls.append((control, "" in CONTROLS.get(control, ())))
        elif name in (")", "]", "}") and calls:
            calls.pop()
        elif name == "," and calls:
            control = calls[-1][0]
            calls[-1] = control, control == "notify"
        elif name == ":" and before in ("(", ",") and calls:
            control = calls[-1][0]
            calls[-1] = control, previous in LABELS or previous in CONTROLS.get(control, ())
        elif token.literal is not None:
            value = token.literal
            rule = None
            if directive and forbidden(path, value, domain):
                rule = "Use a domain port or project adapter"
            elif (not domain and calls and calls[-1][1]
                  and previous in ("(", ":", "?", ",", "+", "")
                  and any(map(str.isalpha, value))):
                rule = "Use context.l10n for visible text"
            if rule:
                result.append(Finding(text.count("\n", 0, token.start) + 1, rule, value))
        before, previous = previous, name
    return result


def git(root, *args):
    return subprocess.check_output(["git", *args], cwd=root).decode("utf-8")


def changed_files(root, tree):
    if tree:
        changes = git(root, "diff", "--no-ext-diff", "--no-textconv", "--name-status",
                      "--find-renames=40%", "--diff-filter=ACMRT", "-z", tree, "--", *PATHS)
        fields = iter(changes.split("\0")[:-1])
        for status in fields:
            first = next(fields)
            if status.startswith(("R", "C")):
                yield first, next(fields)
            else:
                yield None if status == "A" else first, first
    tracked = [] if tree else ["--cached"]
    files = git(root, "ls-files", "-z", "--others", "--exclude-standard", *tracked, "--", *PATHS)
    for path in files.split("\0")[:-1]:
        yield None, path


def check(root, base):
    tree = None
    # GitHub supplies the all-zero SHA on branch creation. An unborn local
    # repository likewise has no previous tree, so check all files there.
    if base != "0" * 40:
        try:
            tree = git(root, "rev-parse", "--quiet", "--verify", "--end-of-options",
                       base + "^{tree}").strip()
        except subprocess.CalledProcessError as error:
            if base != "HEAD" or error.returncode != 1:
                raise ValueError("Missing comparison base. Fetch the requested Git history.") from error
    errors = []
    for old, path in changed_files(root, tree):
        file = root / path
        if not file.is_file() or file.is_symlink():
            continue
        # Compare occurrences, not line numbers. Reformatting and renaming a
        # file preserve existing findings but a second identical copy fails.
        prior = Counter()
        if old:
            original = git(root, "cat-file", "blob", f"{tree}:{old}")
            prior.update((item.rule, item.key) for item in findings(old, original))
        for item in findings(path, file.read_text(encoding="utf-8")):
            key = item.rule, item.key
            if prior[key]:
                prior[key] -= 1
            else:
                errors.append(f"{path}:{item.line}: {item.rule}")
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="HEAD")
    try:
        problems = check(Path(__file__).resolve().parents[1], parser.parse_args().base)
    except (ValueError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
    for problem in problems:
        print(problem)
    if not problems:
        print("No new UI text or dependency violations.")
    raise SystemExit(int(bool(problems)))
