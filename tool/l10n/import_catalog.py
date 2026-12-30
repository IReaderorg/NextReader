"""Bundle typed IReader translations and Omnira-specific messages."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
KEYS = Path(__file__).with_name("catalog.json")
LOCAL = Path(__file__).with_name("omnira")
FALLBACKS = Path(__file__).with_name("local_fallbacks.json")
COVERAGE = Path(__file__).with_name("fallback_coverage.json")
OUTPUT = ROOT / "app/assets/l10n"
DART = ROOT / "app/lib/l10n/catalog.g.dart"
REVISION = "1773288d520e6e45fbd0f71abe347c12f1f5a4a8"
LICENSE_SHA256 = "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4"
TOKEN = re.compile(r"%%|%(?:([1-9]\d*)\$)?([sd])")
MYANMAR = re.compile("[\u1000-\u109f]")
QUANTITIES = {"zero", "one", "two", "few", "many", "other"}
ARGUMENT = re.compile(r"\{([0-9]+)\}")
ALIASES = {"in": "id", "my": "ms", "zh-rCN": "zh-CN", "zh-rTW": "zh-TW"}


def extract(xml):
    if "<!DOCTYPE" in xml or "<!ENTITY" in xml:
        raise ValueError("Resource XML must not contain DTDs")
    result = {}
    for item in ET.fromstring(xml):
        key = item.get("name")
        if not key or item.get("translatable") == "false":
            continue
        if item.tag == "string":
            result[key] = "".join(item.itertext()).strip()
        elif item.tag == "plurals":
            result[key] = {
                child.get("quantity"): "".join(child.itertext()).strip()
                for child in item if child.get("quantity") in QUANTITIES
            }
    return result


def convert(value, types):
    """Return None for wrong types, missing parameters or damaged placeholders."""
    if not isinstance(value, str) or not value or re.search(r"\{\d+\}", value):
        return None
    value = re.sub(r"""\\(["'\\nt])""", lambda match: {
        "n": "\n", "t": "\t"
    }.get(match[1], match[1]), value)
    parts = []
    last = 0
    next_arg = 0
    indexed = None
    seen = set()
    for match in TOKEN.finditer(value):
        prefix = value[last:match.start()]
        if "%" in prefix:
            return None
        parts.append(prefix)
        last = match.end()
        if match[0] == "%%":
            parts.append("%")
            continue
        explicit = match[1] is not None
        if indexed is not None and indexed != explicit:
            return None
        indexed = explicit
        index = int(match[1]) - 1 if explicit else next_arg
        next_arg += 1
        if index >= len(types) or match[2] != types[index]:
            return None
        seen.add(index)
        parts.append("{" + str(index) + "}")
    if "%" in value[last:] or seen != set(range(len(types))):
        return None
    parts.append(value[last:])
    return "".join(parts)


def read_folder(folder):
    entries = {}
    for file in sorted(folder.glob("*.xml")):
        entries.update(extract(file.read_text(encoding="utf-8-sig")))
    return entries


def source_values(entry, source):
    if isinstance(entry, str):
        return source.get(entry), []
    if "key" in entry:
        value = source.get(entry["key"])
        if entry["key"] == "welcome_to_ireader_1":
            # Preserve the translated sentence. The app supplies its own name.
            if not isinstance(value, str) or value.count("IReader") != 1 or "%" in value:
                value = None
            else:
                value = value.replace("IReader", "%1$s")
        return value, entry.get("args", [])
    return {k: source.get(v) for k,v in entry.items() if k in QUANTITIES}, entry["args"]


def english_label(value, spec):
    """Preserve the host screen's casing without rewriting translated labels."""
    if not isinstance(spec, dict) or "english" not in spec:
        return value
    label = spec["english"]
    if not isinstance(value, str) or not isinstance(label, str) or not label.strip():
        raise ValueError("Expected a plain English label")
    if spec.get("args") or value.rstrip(".:").casefold() != label.rstrip(".:").casefold():
        raise ValueError("Only label casing and trailing punctuation may differ")
    return label


def signature(value):
    source = value.get("other") if isinstance(value, dict) else value
    if not isinstance(source, str):
        raise ValueError("Missing English source")
    types = {}
    for i, match in enumerate(m for m in TOKEN.finditer(source) if m[0] != "%%"):
        index = int(match[1]) - 1 if match[1] else i
        types[index] = match[2]
    return [types[i] for i in range(len(types))]


def translated(value, types):
    if isinstance(value, dict):
        choices = {k: convert(v, types) for k, v in value.items()}
        return choices if choices.get("other") and all(choices.values()) else None
    return convert(value, types)


def quote(text):
    return "'" + text.replace("\\", "\\\\").replace("'", "\\'").replace("$", "\\$").replace("\n", "\\n").replace("\t", "\\t") + "'"


def generate_dart(english, signatures):
    lines = [
        "// Generated by tool/l10n/import_catalog.py from IReader. See assets/l10n/NOTICE.txt.",
        "// dart format off",
        "part of 'app_strings.dart';",
        "",
        "mixin _Messages {",
        "  String _text(String key, String fallback, [List<Object> args = const []]);",
        "  String _plural(String key, int count, Map<String, String> fallback);",
        "",
    ]
    for name, value in english.items():
        args, types = signatures[name]
        if isinstance(value, dict):
            if types != ["d"]:
                raise ValueError("Plural messages need a single integer argument")
            choices = ", ".join(quote(k) + ": " + quote(v) for k, v in value.items())
            lines.append(f"  String {name}(int count) => _plural('{name}', count, const {{{choices}}});")
        elif args:
            parameters = ", ".join(("int " if kind == "d" else "String ") + arg for arg, kind in zip(args, types))
            lines.append(f"  String {name}({parameters}) => _text('{name}', {quote(value)}, [{', '.join(args)}]);")
        else:
            lines.append(f"  String get {name} => _text('{name}', {quote(value)});")
    return "\n".join([*lines, "}", "// dart format on", ""])


def arguments(text):
    if not isinstance(text, str) or not text.strip():
        raise ValueError("Expected a non-empty message")
    indexes = set(ARGUMENT.findall(text))
    if indexes != {str(i) for i in range(len(indexes))} or re.search(r"[{}]", ARGUMENT.sub("", text)):
        raise ValueError("Use sequential placeholders starting at {0}")
    return len(indexes)


def message_shape(value):
    if not isinstance(value, dict):
        return arguments(value)
    if "other" not in value or not value.keys() <= QUANTITIES:
        raise ValueError("Invalid plural categories")
    for category, text in value.items():
        count = arguments(text)
        # Some languages express zero, singular or dual without a numeral.
        if count != 1 and not (count == 0 and category in {"zero", "one", "two"}):
            raise ValueError("Plural messages take a single {0} count")
    return "plural"


def unique(pairs):
    values = dict(pairs)
    if len(values) != len(pairs):
        raise ValueError("Duplicate message, locale or plural category")
    return values


def fill_missing(catalogs, fallbacks):
    """Fill untranslated imported labels, leaving upstream translations authoritative."""
    if not isinstance(fallbacks, dict):
        raise ValueError("Expected a map of imported labels")
    result = {tag: dict(messages) for tag, messages in catalogs.items()}
    coverage = {}
    for key, translations in sorted(fallbacks.items()):
        if "." in key or key not in result["en"] or not isinstance(translations, dict) or not translations:
            raise ValueError(f"Invalid imported label or fallback for {key}")
        expected = message_shape(result["en"][key])
        for tag, value in translations.items():
            if tag == "en" or tag not in result or message_shape(value) != expected:
                raise ValueError(f"Invalid fallback for {key} in {tag}")
            if key not in result[tag]:
                result[tag][key] = value
                coverage.setdefault(tag, []).append(key)
    return result, coverage


def merge_local(catalogs, folder=LOCAL):
    # Upstream identifiers cannot contain dots. Rebuild the local namespace
    # from scratch so deleting a translation restores the English fallback.
    result = {
        tag: {key: value for key, value in data.items() if "." not in key}
        for tag, data in catalogs.items()
    }
    # Path ordering varies by OS. Keep the checked-in order for camelCase names.
    for file in sorted(folder.glob("*.json"), key=lambda path: (path.name.casefold(), path.name)):
        entries = json.loads(file.read_text(encoding="utf-8"), object_pairs_hook=unique)
        if not isinstance(entries, dict):
            raise ValueError(f"Expected a message map in {file.name}")
        for key, translations in entries.items():
            if key.split(".")[0] != file.stem or not re.fullmatch(r"[a-z][a-zA-Z0-9]*(?:\.[a-z][a-zA-Z0-9]*)+", key):
                raise ValueError(f"Invalid key {key} in {file.name}")
            if not isinstance(translations, dict) or "en" not in translations:
                raise ValueError(f"Missing English message for {key}")
            expected = message_shape(translations["en"])
            for tag, value in translations.items():
                if tag not in result or message_shape(value) != expected:
                    raise ValueError(f"Invalid locale or message for {key} in {tag}")
                result[tag][key] = value
    return result


def generate(source):
    license_bytes = (source / "LICENSE").read_bytes().replace(b"\r\n", b"\n")
    expected = (ROOT / "LICENSE").read_bytes().replace(b"\r\n", b"\n")
    if license_bytes != expected or hashlib.sha256(license_bytes).hexdigest() != LICENSE_SHA256:
        raise ValueError("IReader license differs from the project license. Review attribution before importing.")
    resource = source / "i18n/src/commonMain/composeResources"
    specs = json.loads(KEYS.read_text(encoding="utf-8"))
    reference = read_folder(resource / "values")
    english = {}
    signatures = {}
    for name, entry in specs.items():
        value, args = source_values(entry, reference)
        types = signature(value)
        if not re.fullmatch("[a-z][a-zA-Z0-9]*", name) or len(args) != len(types):
            raise ValueError(f"Invalid catalog definition for {name}")
        signatures[name] = args, types
        english[name] = english_label(translated(value, types), entry)
        if english[name] is None:
            raise ValueError(f"Invalid English message for {name}")

    catalogs = {"en": english}
    for folder in sorted(resource.glob("values-*")):
        raw = folder.name.removeprefix("values-")
        language = ALIASES.get(raw, raw)
        if language in catalogs or not re.fullmatch(r"[a-z]{2,3}(?:-[A-Z]{2})?", language):
            raise ValueError(f"Review locale mapping for {raw}")
        entries = read_folder(folder)
        selected = {}
        for name, entry in specs.items():
            value, _ = source_values(entry, entries)
            localized = translated(value, signatures[name][1])
            if localized is None or isinstance(localized, dict) != isinstance(english[name], dict):
                continue
            # The historic values-my file mixes two languages. Its navigation
            # and almost all selected messages are Malay. Omit the Burmese entries.
            if raw == "my" and MYANMAR.search(str(localized)):
                continue
            selected[name] = localized
        catalogs[language] = selected

    files = {DART: generate_dart(english, signatures), OUTPUT / "LICENSE.txt": license_bytes.decode("utf-8")}
    return bundle(files, catalogs)


def local_only():
    catalogs = {
        file.stem: json.loads(file.read_text(encoding="utf-8"))
        for file in sorted(OUTPUT.glob("*.json"))
    }
    # The offline input is a previous bundle. Remove only the labels supplied
    # by the last merge so edits and removals work without the upstream tree.
    if COVERAGE.exists():
        coverage = json.loads(COVERAGE.read_text(encoding="utf-8"), object_pairs_hook=unique)
        for tag, keys in coverage.items():
            if tag == "en" or tag not in catalogs or not isinstance(keys, list):
                raise ValueError(f"Invalid fallback coverage for {tag}")
            for key in keys:
                if key not in catalogs["en"] or "." in key:
                    raise ValueError(f"Invalid fallback coverage for {key} in {tag}")
                catalogs[tag].pop(key, None)
    return bundle({}, catalogs)


def bundle(files, catalogs):
    fallbacks = json.loads(FALLBACKS.read_text(encoding="utf-8"), object_pairs_hook=unique)
    catalogs, coverage = fill_missing(catalogs, fallbacks)
    files[COVERAGE] = json.dumps(coverage, sort_keys=True, indent=2) + "\n"
    catalogs = merge_local(catalogs)
    files[OUTPUT / "NOTICE.txt"] = (
        "Omnira interface translations\n"
        "Adapted from IReader and its translation contributors under Apache License 2.0.\n"
        f"https://github.com/IReaderorg/IReader/tree/{REVISION}/i18n/src/commonMain/composeResources\n"
        "Omnira selects interface strings, maps locale names and converts format arguments and plurals.\n"
        "Omnira contributes supplementary messages under dotted keys.\n"
        "Generated by tool/l10n/import_catalog.py. See LICENSE.txt for the license terms.\n"
    )
    for tag, data in catalogs.items():
        files[OUTPUT / f"{tag}.json"] = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    return files, catalogs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--source", type=Path, default=ROOT.parent / "IReader")
    mode.add_argument("--local-only", action="store_true", help="Merge Omnira messages into bundled locale files offline")
    parser.add_argument("--check", action="store_true")
    options = parser.parse_args()
    files, catalogs = local_only() if options.local_only else generate(options.source.resolve())
    stale = []
    for file, text in files.items():
        if file.exists() and file.read_text(encoding="utf-8") == text:
            continue
        if options.check:
            stale.append(file.name)
        else:
            file.parent.mkdir(exist_ok=True, parents=True)
            staged = file.with_suffix(file.suffix + ".new")
            staged.write_text(text, encoding="utf-8", newline="\n")
            staged.replace(file)
    extras = set(OUTPUT.glob("*.json")) - files.keys()
    stale.extend(sorted(file.name for file in extras))
    if stale:
        sys.exit("Catalog drift: " + ", ".join(stale))
    print(f"{len(catalogs)} locales, {len(catalogs['en'])} interface keys")
    print(" ".join(f"{tag}={len(data)}" for tag, data in catalogs.items()))


if __name__ == "__main__":
    main()
