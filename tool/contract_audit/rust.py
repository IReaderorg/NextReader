"""The small, named-DTO subset of Rust used by the shared API.

Deliberately reject unknown declarations on a reachable wire type. This is a
contract guard for the project's conventions, not a Rust compiler.
"""
from dataclasses import dataclass
import re

from . import API

_WORD = r"[A-Za-z_]\w{0,127}"
_ATTRS = r"(?:#\[[^]]+]\s*)*"
_PUBLIC = re.compile(rf"^pub\s+(?:async\s+)?fn\s+({_WORD})\s*\(([^{{}}]*)\)\s*(?:->\s*([^{{]+))?\s*{{", re.M)
_DECL = re.compile(rf"^({_ATTRS})pub\s+(struct|enum)\s+({_WORD})\s*{{", re.M)
_MEMBER = re.compile(rf"({_ATTRS})(?:pub\s+)?({_WORD})(?:\s*:\s*(.+))?", re.S)
_QUOTED = r'''"(?:\\.|[^"\\])*"|(?:'(?:\\.|[^'\\\n])*')'''
_LEX = re.compile(r'''\br(?P<hash>#{0,32})".*?"(?P=hash)|''' + _QUOTED
                  + r'''|//[^\n]*|/\*.*?\*/''', re.S)


def clean(text):
    """Retain literals such as RPC labels, strip comments and raw fixtures."""
    def mask(match):
        value = match.group()
        if value[0] in ('"', "'") and "\n" not in value:
            return value
        return "\n" * value.count("\n") + " "
    return _LEX.sub(mask, text)


def camel(name):
    parts = name.split("_")
    return parts[0][:1].lower() + parts[0][1:] + "".join(p[:1].upper()+p[1:] for p in parts[1:])


def parts(body):
    """Argument and field lists may contain nested generic types and attributes."""
    start = depth = 0
    for at, char in enumerate(body + ","):
        if char in "<[({":
            depth += 1
        elif char in ">])}":
            depth -= 1
        elif char == "," and not depth:
            if value := body[start:at].strip():
                yield value
            start = at+1
    if depth:
        raise ValueError("Unbalanced declaration")


def compact(value):
    return re.sub(r"\s+", "", value)


def _line(source, match):
    return source.count("\n", 0, match.start())+1


@dataclass(frozen=True)
class Signature:
    line: int
    args: tuple
    returns: str

    def types(self):
        return [v for _, v in self.args] + [self.returns]


def functions(source, findings):
    source = clean(source)
    result = {}
    for match in _PUBLIC.finditer(source):
        name, params, returns = match.groups()
        line = _line(source, match)
        if name in result:
            findings.issue("duplicateApi", API, f"Keep a single declaration of {name}.", line)
        args = []
        for field in parts(params):
            key, _, ty = field.partition(":")
            if not re.fullmatch(_WORD, key.strip()) or not ty:
                findings.issue("signature", API, f"Use named arguments on {name}.", line)
            args.append((key.strip(), compact(ty)))
        result[name] = Signature(line, tuple(args), compact(returns or "()"))
    if source and (not result or len(result) != len(re.findall(r"^pub\s+(?:async\s+)?fn\s+", source, re.M))):
        findings.issue("signature", API, "Ensure public functions have a distinct, supported signature.")
    return result


@dataclass(frozen=True)
class Member:
    name: str
    wire: str
    type: str
    default: bool
    aliases: tuple


@dataclass
class Model:
    path: str
    line: int
    kind: str
    members: dict
    strict: bool
    flags: tuple

    def types(self):
        return [f.type for f in self.members.values()]


def _setting(attrs, name):
    found = re.search(rf'\b{name}\s*=\s*"([^"]+)"', attrs)
    return found[1] if found else None


def _model(path, text, match, findings):
    attrs, kind, name = match.groups()
    line = _line(text, match)
    flags = tuple(k for k in ("Serialize", "Deserialize") if re.search(rf"\b{k}\b", attrs))
    model = Model(path, line, kind, {}, "deny_unknown_fields" in attrs, flags)
    depth = 1
    for index in range(match.end(), len(text)):
        depth += (text[index] == "{") - (text[index] == "}")
        if not depth:
            break
    if depth:
        raise ValueError("Incomplete model")
    case = _setting(attrs, "rename_all")
    raw = text[match.end():index]
    for part in parts(raw):
        entry = _MEMBER.fullmatch(part)
        if not entry or (entry[3] is None) != (kind == "enum"):
            code = "enumShape" if kind == "enum" else "fieldShape"
            findings.issue(code, path, f"Declare an explicit wire representation for {name}.", line)
            continue
        attributes, key, ty = entry.groups()
        wire = _setting(attributes, "rename") or (camel(key) if case == "camelCase" else key)
        aliases = tuple(sorted(re.findall(r'\balias\s*=\s*"([^"]+)"', attributes)))
        default = bool(re.search(r"\bdefault\b", attributes))
        if wire in model.members or wire != camel(key) or case not in ("camelCase", None):
            findings.issue("wireName", path, f"Align {name}.{key} with its camelCase wire name.", line)
        model.members[wire] = Member(key, wire, compact(ty or ""), default, aliases)
    return model


def references(declarations):
    for declaration in declarations:
        for value in declaration.types():
            for ty in re.findall(r"\b[A-Z]\w*\b", value):
                if ty not in {"Result", "Vec", "Option", "String"}:
                    yield ty


def reachable(declarations, models):
    pending = set(references(declarations))
    used = set()
    while pending:
        name = pending.pop()
        used.add(name)
        if name in models:
            pending.update(set(references([models[name]])) - used)
    return used


def models(files, api, findings):
    """Follow nested field types. Internal engine types are outside the contract."""
    candidates = {}
    for path, source in files.items():
        if not path.startswith("engine/src/"):
            continue
        text = clean(source)
        for match in _DECL.finditer(text):
            candidates.setdefault(match[3], []).append((path, text, match))
    result = {}
    pending = set(references(api.values()))
    seen = set()
    while pending:
        name = min(pending)
        pending.remove(name)
        seen.add(name)
        matches = candidates.get(name, [])
        if len(matches) != 1:
            findings.issue("modelDeclaration", API, f"Resolve {name} to exactly one wire model.")
            continue
        model = _model(*matches[0], findings)
        result[name] = model
        pending.update(set(references([model])) - seen)
    return result


def dart_type(value):
    """Canonical representation for comparing named parameters and responses."""
    value = re.sub(r"(?:\w+::)+", "", value)
    if value.startswith("Result<") and value.endswith(">"):
        value = next(parts(value[7:-1]))
    if value.startswith("Option<") and value.endswith(">"):
        return dart_type(value[7:-1]) + "?"
    if value.startswith("Vec<") and value.endswith(">"):
        return f"List<{dart_type(value[4:-1])}>"
    if re.fullmatch(r"[iu](?:8|16|32|64)", value):
        return "int"
    return {"f64": "double", "f32": "double", "()": "void"}.get(value, value)
