"""The existing change guard for Dart directives and direct control text."""
import posixpath
import re
from typing import NamedTuple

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
    "NavigationRailDestination": {"label"}, "NavigationDestination": {"label"}, "BottomNavigationBarItem": {"label"},
    "EmptyPanel": {"title", "message"}, "ActionTile": {"title", "subtitle"},
    "HomeToolbar": {"", "hint"}, "SectionHeader": {""},
    "AlertDialog": {"semanticLabel"}, "SearchBar": {"hintText"},
    "NavigationDrawerDestination": {"label"}, "ChoiceChip": {"tooltip"},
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
    return ("/bridge/" in local or "/generated/" in local or "/data/" in local
            or (domain and "/domain/" not in local))


class Finding(NamedTuple):
    line: int
    rule: str
    key: str


def is_presentation(path, parsed):
    # Some screens live directly under a feature, alongside its services.
    return (path == "app/lib/app.dart" or "/presentation/" in path or "/design/" in path
            or path.endswith(("_screen.dart", "_page.dart", "_sheet.dart", "_widget.dart"))
            or any(t.name in {"StatelessWidget", "StatefulWidget"} for t in parsed))


def findings(path, text, *, parsed=None):
    if "/data/" in path or path.startswith("app/lib/platform/"):
        return []
    domain = "/domain/" in path
    source = list(tokens(text)) if parsed is None else parsed
    if not domain and not is_presentation(path, source):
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
