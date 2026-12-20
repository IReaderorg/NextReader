"""Small source inspections. Internal keys identify occurrences and never leave the process."""
from dataclasses import dataclass, field
import json
from pathlib import PurePosixPath
import posixpath
import re
import tomllib
from typing import NamedTuple

from architecture_dart import COMMENT, UI_PACKAGES, findings, is_presentation, tokens
from contract_audit import API
from l10n.import_catalog import message_shape, unique


class Issue(NamedTuple):
    path: str
    line: int
    rule: str
    key: str
    severity: str = "error"
    count: int = 1


@dataclass
class Source:
    issues: list[Issue] = field(default_factory=list)
    imports: list[str] = field(default_factory=list)
    packages: set[str] = field(default_factory=set)
    package: str = ""
    messages: dict[str, int] = field(default_factory=dict)
    keys: set[str] = field(default_factory=set)
    schema: int | None = None
    migrations: set[str] = field(default_factory=set)
    sql: tuple[str, ...] = ()
    magic: set[str] = field(default_factory=set)


SCHEMA = "engine/src/data/sqlite.rs"
BACKUP = "engine/src/data/backup.rs"
LIBRARIES = {"nextreader_engine", "nextreader_source_host", "nextreader_source_sdk"}
FRONTENDS = {"nextreader_cli", "nextreader_server", "nextreader_source_cli"}
NETWORK = {"http", "dio", "graphql", "web_socket_channel", "web_socket", "retrofit"}
PROCESSORS = {"jsonDecode", "jsonEncode", "openDatabase", "ZipDecoder", "HttpClient",
              "WebSocket", "GZipDecoder", "SqliteDatabase", "File"}
NETWORK_CALLS = {("Socket", "connect"), ("WebSocket", "connect"), ("HttpServer", "bind")}
PROCESS_CALLS = {("json", "decode"), ("json", "encode"), ("XmlDocument", "parse"),
                 ("utf8", "decode"), ("SharedPreferences", "getInstance")}
FEATURE = re.compile(r"^app/lib/features/([a-zA-Z0-9_]+)/")
MESSAGE = re.compile(r"[a-z]\w*(?:\.[a-z]\w*)+")
DEPENDENCY = re.compile(r"[A-Za-z0-9_-]{1,100}")


def feature(path):
    match = FEATURE.match(path)
    return match[1] if match else None


def dart(path, text, doc):
    parsed = list(tokens(text))
    presentation = is_presentation(path, parsed)
    localization = path.startswith("app/lib/l10n/")
    owner = feature(path)
    if not localization:
        for item in findings(path, text, parsed=parsed):
            rule = "dart.uiLiteral" if item.rule.startswith("Use context") else "dart.boundary"
            doc.issues.append(Issue(path, item.line, rule, item.key))

    def issue(token, rule, key, *, severity="error"):
        doc.issues.append(Issue(path, text.count("\n", 0, token.start) + 1, rule, key, severity))

    directive = ""
    for i, token in enumerate(parsed):
        word = token.name
        if word in ("import", "export"):
            directive = word
        elif word == ";":
            directive = ""
        elif directive and token.literal is not None:
            value = token.literal
            if value.startswith("package:nextreader/"):
                target = "app/lib/" + value.removeprefix("package:nextreader/")
            elif value.startswith(("package:", "dart:")):
                vendor = value.removeprefix("package:").split("/", 1)[0]
                if owner and not presentation and "/domain/" not in path:
                    if vendor in NETWORK:
                        issue(token, "dart.network", vendor)
                    elif value.startswith("package:") and vendor not in UI_PACKAGES:
                        issue(token, "dart.vendor", vendor, severity="review")
                continue
            else:
                target = posixpath.join(posixpath.dirname(path), value)
            target = posixpath.normpath(target)
            doc.imports.append(target)
            peer = feature(target)
            if owner and "/data/" in path and "/presentation/" in target:
                issue(token, "dart.boundary", target)
            if owner and peer and owner != peer and any(
                layer in path and layer in target for layer in ("/presentation/", "/data/")
            ):
                issue(token, "dart.featureCoupling", target, severity="review")
        elif localization and token.literal and i >= 2 and parsed[i - 1].name == "(":
            if parsed[i - 2].name in ("_text", "_plural") and MESSAGE.fullmatch(token.literal):
                doc.messages[token.literal] = text.count("\n", 0, token.start) + 1
        elif (owner or presentation) and word == "(" and i:
            call = parsed[i - 1].name
            method = (parsed[i - 3].name, call) if i >= 3 and parsed[i - 2].name == "." else None
            if method in NETWORK_CALLS or call == "HttpClient":
                issue(token, "dart.network", call)
            elif presentation and (call in PROCESSORS or method in PROCESS_CALLS):
                issue(token, "dart.processing", call)


def catalog(path, text, doc):
    namespace = PurePosixPath(path).stem
    try:
        labels = json.loads(text, object_pairs_hook=unique)
        if not isinstance(labels, dict):
            raise ValueError
    except (ValueError, TypeError, RecursionError):
        doc.issues.append(Issue(path, 1, "localization.invalid", "catalog"))
        return
    for key, translations in labels.items():
        doc.keys.add(key)
        try:
            if (not MESSAGE.fullmatch(key) or not key.startswith(namespace + ".")
                    or not isinstance(translations, dict) or "en" not in translations):
                raise ValueError
            shape = message_shape(translations["en"])
            if any(message_shape(value) != shape for value in translations.values()):
                raise ValueError
        except (ValueError, TypeError, RecursionError):
            doc.issues.append(Issue(path, 1, "localization.invalid", key))


def manifest(path, text, doc):
    if path == "app/pubspec.yaml":
        doc.package = "nextreader"
        production = False
        for line in text.splitlines():
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not line[0].isspace():
                production = line.split("#")[0].strip() == "dependencies:"
            elif production and (match := re.match(r"^  ([a-zA-Z0-9_]+):", line)):
                if DEPENDENCY.fullmatch(match[1]):
                    doc.packages.add(match[1])
                else:
                    doc.issues.append(Issue(path, 1, "manifest.invalid", "dependency"))
        return
    try:
        manifest = tomllib.loads(text)
        doc.package = manifest["package"]["name"]
        if not DEPENDENCY.fullmatch(doc.package):
            raise ValueError
        for section in [manifest, *manifest.get("target", {}).values()]:
            for alias, spec in section.get("dependencies", {}).items():
                config = spec if isinstance(spec, dict) else {}
                name = config.get("package", alias)
                if not DEPENDENCY.fullmatch(name):
                    raise ValueError
                doc.packages.add(name)
                if doc.package in LIBRARIES and name in FRONTENDS:
                    doc.issues.append(Issue(path, 1, "cargo.direction", name))
                if doc.package == "nextreader_cli" and (
                    name in {"flutter_rust_bridge", "tao", "wry"}
                    or (name in {"nextreader_engine", "nextreader_server"}
                        and (config.get("default-features") is not False
                             or {"flutter", "desktop", "default"} & set(config.get("features", []))))
                ):
                    doc.issues.append(Issue(path, 1, "cargo.features", name))
    except (KeyError, ValueError, AttributeError, TypeError, RecursionError):
        doc.issues.append(Issue(path, 1, "manifest.invalid", "manifest"))


# Read import paths and schema declarations. Skip comments, normal and raw
# strings and inline test modules, including nested groups in a Rust use item.
RUST = re.compile(r'//[^\n]*|/\*|(?:b|c)?r(?P<h>#{0,255})".*?"(?P=h)|(?:b|c)?"(?:\\.|[^"\\])*"'
                  r"|'(?:\\.|[^'\\])'|::|\w+|\S", re.DOTALL)
PLATFORM = {"rusqlite", "sqlx", "diesel", "reqwest", "ureq", "flutter_rust_bridge",
            "nextreader_server", "nextreader_source_host", "wasmi"}
PERSISTENCE = {"rusqlite", "sqlx", "diesel"}


def rust_tokens(text):
    cursor = 0
    while match := RUST.search(text, cursor):
        cursor = match.end()
        if match[0].startswith("//"):
            continue
        if match[0] == "/*":
            depth = 1
            while depth and (part := COMMENT.search(text, cursor)):
                depth += 1 if part[0] == "/*" else -1
                cursor = part.end()
            continue
        yield match[0], match.start()


def rust(path, text, doc):
    domain = path == "engine/src/domain.rs" or path.startswith("engine/src/domain/")
    adapter = path == API or path.startswith(("engine/cli/", "engine/server/"))
    if not (domain or adapter or path in (SCHEMA, BACKUP)):
        return
    words = list(rust_tokens(text))
    names = [name for name, _ in words]
    i = 0
    while i < len(names):
        word, start = words[i]
        if word == "#" and (names[i:i+7] == ["#", "[", "cfg", "(", "test", ")", "]"]
                            or names[i:i+4] == ["#", "[", "test", "]"]):
            # Skip the immediately following item, never the rest of the file.
            depth = 0
            while i < len(names):
                token = names[i]
                i += 1
                depth += (token == "{") - (token == "}")
                if depth == 0 and token in ("}", ";"):
                    break
            continue
        if path == SCHEMA and word == "SCHEMA_VERSION" and names[i+1:i+4] == [":", "u32", "="]:
            if i + 4 < len(names) and names[i+4].isdigit():
                doc.schema = int(names[i+4])
        elif path == SCHEMA and word == "include_str" and names[i+1:i+3] == ["!", "("]:
            if i + 3 < len(names) and names[i+3].endswith('.sql"'):
                doc.migrations.add("engine/src/data/" + names[i+3].strip('"'))
        elif path == BACKUP and word.endswith("MAGIC") and i and names[i-1] == "const":
            for value in names[i+1:i+12]:
                if value.startswith('b"'):
                    doc.magic.add(value)
                    break
        elif (word == "use" or names[i+1:i+2] == ["::"]
              or names[i:i+2] == ["extern", "crate"]):
            if word == "use":
                end = next((j for j in range(i+1, len(names)) if names[j] == ";"), len(names))
                span = names[i+1:end]
                i = end
            else:
                span = names[i:i+3]
            forbidden = set(span) & PLATFORM
            if domain and (
                forbidden
                or {"crate", "super"}.intersection(span)
                and {"data", "api", "frb_generated"}.intersection(span)
                or "std" in span and {"fs", "net", "process"}.intersection(span)
            ):
                doc.issues.append(Issue(path, text.count("\n", 0, start)+1,
                                        "rust.domain", "".join(span)))
            elif adapter and forbidden & PERSISTENCE:
                doc.issues.append(Issue(path, text.count("\n", 0, start)+1,
                                        "rust.database", "".join(span)))
        i += 1


SQL = re.compile(r"--[^\n]*|/\*.*?\*/|'(?:''|[^'])*'|\"(?:\"\"|[^\"])*\"|\w+|\S", re.DOTALL)


def inspect(path, text):
    doc = Source()
    if path.endswith(".dart"):
        dart(path, text, doc)
    elif path.endswith(".json"):
        catalog(path, text, doc)
    elif path.endswith((".toml", ".yaml")):
        manifest(path, text, doc)
    elif path.endswith(".sql"):
        doc.sql = tuple(token.lower() if token.isascii() and token.isidentifier() else token
                        for token in SQL.findall(text) if not token.startswith(("--", "/*")))
    else:
        rust(path, text, doc)
    return doc
