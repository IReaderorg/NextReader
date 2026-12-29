"""Generates plain JSON-serializable Dart models mirroring the FRB wire classes.

The generated FRB bindings only compile on native platforms (they import
`frb_generated.dart`). The Flutter web build talks to `omnira-server`
over JSON RPC, so it needs classes with the same names/fields plus
`fromJson`/`toJson`. Run from the repository root:

    python tool/gen_http_models.py
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
GENERATED = ROOT / "app" / "lib" / "bridge" / "generated"
OUTPUT = ROOT / "app" / "lib" / "bridge" / "http" / "wire_models.dart"

SOURCES = [
    GENERATED / "domain.dart",
    GENERATED / "domain" / "activity.dart",
    GENERATED / "domain" / "annotations.dart",
    GENERATED / "domain" / "health.dart",
    GENERATED / "domain" / "linked.dart",
    GENERATED / "domain" / "migration.dart",
    GENERATED / "domain" / "collection_page.dart",
    GENERATED / "domain" / "category_rules.dart",
    GENERATED / "domain" / "quotes.dart",
    GENERATED / "domain" / "reading_preferences.dart",
    GENERATED / "domain" / "reading_rules.dart",
    GENERATED / "domain" / "similar_titles.dart",
    GENERATED / "domain" / "downloads.dart",
    GENERATED / "domain" / "storage.dart",
    GENERATED / "domain" / "cloud_sync.dart",
    GENERATED / "domain" / "personal_sync.dart",
    GENERATED / "domain" / "drive.dart",
    GENERATED / "data" / "drive.dart",
    GENERATED / "domain" / "reader_font.dart",
    GENERATED / "domain" / "statistics.dart",
    GENERATED / "domain" / "translations.dart",
    GENERATED / "domain" / "translation_service.dart",
    GENERATED / "domain" / "source_comparison.dart",
    GENERATED / "domain" / "speech_service.dart",
    GENERATED / "domain" / "speech_profiles.dart",
    GENERATED / "domain" / "sync_config.dart",
    GENERATED / "domain" / "tracking.dart",
    GENERATED / "domain" / "community.dart",
    GENERATED / "domain" / "app_updates.dart",
    GENERATED / "domain" / "illustrated.dart",
    GENERATED / "domain" / "source_preferences.dart",
    GENERATED / "domain" / "source_health.dart",
    GENERATED / "domain" / "update_policy.dart",
    GENERATED / "domain" / "offline_media.dart",
    GENERATED / "domain" / "discovery.dart",
    GENERATED / "domain" / "repositories.dart",
    GENERATED / "domain" / "attachments.dart",
    GENERATED / "domain" / "source_accounts.dart",
    GENERATED / "domain" / "plugins.dart",
    GENERATED / "domain" / "plugin_tools.dart",
    GENERATED / "domain" / "video.dart",
    GENERATED / "domain" / "art_generation.dart",
    GENERATED / "domain" / "community_translations.dart",
    GENERATED / "domain" / "diagnostics.dart",
    GENERATED / "domain" / "reviews.dart",
    GENERATED / "domain" / "shelf.dart",
    GENERATED / "domain" / "shelf_query.dart",
    GENERATED / "data" / "restore.dart",
    GENERATED / "data" / "wasm_sources.dart",
]

SCALARS = {"int", "double", "bool", "String"}


def parse_enums(source: str):
    """Mirror unit enums. Rust uses serde rename_all = camelCase on the wire."""
    for name, body in re.findall(r"^enum (\w+)\s*\{([^}]*)\}", source, re.MULTILINE):
        variants = re.sub(r"//[^\n]*", "", body).strip().rstrip(";").strip().rstrip(",")
        values = [item.strip() for item in variants.split(",")]
        if any(not re.fullmatch(r"\w+", value) for value in values):
            raise ValueError(f"{name} needs an explicit HTTP wire representation")
        yield name, values


def parse_classes(path: pathlib.Path):
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    index = 0
    while index < len(lines):
        header = re.match(r"^class (\w+) \{$", lines[index])
        if not header:
            index += 1
            continue
        name = header.group(1)
        body = []
        index += 1
        while index < len(lines) and lines[index] != "}":
            body.append(lines[index])
            index += 1
        yield name, "\n".join(body)


def parse_fields(name: str, body: str):
    fields = []
    for match in re.finditer(r"^\s{2}final (.+?) (\w+);", body, re.MULTILINE):
        type_name, field = match.group(1), match.group(2)
        fields.append((type_name, field))
    return fields


def dart_type(type_name: str) -> str:
    if type_name == "PlatformInt64":
        return "int"
    if type_name == "PlatformInt64?":
        return "int?"
    return type_name


def escaped(values) -> bool:
    # FRB suffixes Dart keywords such as "library" with an underscore.
    # Serde's camelCase encoding uses the original Rust variant name.
    return any(value.endswith("_") for value in values)


def emit_enum(name: str, values) -> str:
    if not escaped(values):
        return f"enum {name} {{ {', '.join(values)} }}"
    variants = ", ".join(f"{value}('{value.removesuffix('_')}')" for value in values)
    return (
        f"enum {name} {{ {variants};\n"
        f"  const {name}(this.wireName);\n"
        "  final String wireName;\n"
        f"  static {name} fromWire(String value) =>\n"
        "      values.firstWhere((e) => e.wireName == value);\n}"
    )


def enum_reader(name: str, enums) -> str:
    return f"{name}.fromWire" if escaped(enums[name]) else f"{name}.values.byName"


def from_json_expr(type_name: str, access: str, indent: str, enums) -> str:
    optional = type_name.endswith("?")
    base = type_name[:-1] if optional else type_name
    if base == "PlatformInt64":
        base = "int"
    if base in enums:
        expr = f"{enum_reader(base, enums)}({access} as String)"
        return f"{access} == null ? null : {expr}" if optional else expr
    if base in SCALARS:
        if base == "int":
            expr = f"({access} as num).toInt()"
        elif base == "double":
            expr = f"({access} as num).toDouble()"
        else:
            expr = f"{access} as {base}"
        if optional:
            if base == "int":
                return f"({access} as num?)?.toInt()"
            if base == "double":
                return f"({access} as num?)?.toDouble()"
            return f"{access} as {base}?"
        return expr
    if base in ("Uint8List", "Uint32List"):
        expr = f"{base}.fromList([for (final e in {access} as List) (e as num).toInt()])"
        return expr if not optional else f"{access} == null ? null : {expr}"
    if base.startswith("List<"):
        inner = base[5:-1]
        if inner in enums:
            expr = f"[for (final e in {access} as List) {enum_reader(inner, enums)}(e as String)]"
        elif inner in ("int", "String", "double"):
            if inner == "int":
                expr = f"[for (final e in {access} as List) (e as num).toInt()]"
            elif inner == "double":
                expr = f"[for (final e in {access} as List) (e as num).toDouble()]"
            else:
                expr = f"List<String>.from({access} as List)"
        else:
            expr = (
                f"[\n{indent}  for (final e in {access} as List)\n"
                f"{indent}    {inner}.fromJson(e as Map<String, dynamic>),\n{indent}]"
            )
        return expr if not optional else f"{access} == null ? null : {expr}"
    expr = f"{base}.fromJson({access} as Map<String, dynamic>)"
    if optional:
        return f"{access} == null ? null : {expr}"
    return expr


def to_json_expr(type_name: str, field: str, enums) -> str:
    optional = type_name.endswith("?")
    base = type_name[:-1] if optional else type_name
    if base == "PlatformInt64":
        base = "int"
    if base in enums:
        key = "wireName" if escaped(enums[base]) else "name"
        return f"{field}?.{key}" if optional else f"{field}.{key}"
    if base.startswith("List<") and base[5:-1] in enums:
        access = "?." if optional else "."
        key = "wireName" if escaped(enums[base[5:-1]]) else "name"
        return f"{field}{access}map((e) => e.{key}).toList()"
    if base in SCALARS:
        return field
    if optional:
        if base in ("Uint8List", "Uint32List", "List<int>", "List<double>", "List<String>"):
            return f"{field}?.toList()"
        if base.startswith("List<"):
            return f"{field}?.map((e) => e.toJson()).toList()"
        return f"{field}?.toJson()"
    if base in ("Uint8List", "Uint32List", "List<int>"):
        return f"List<int>.from({field})"
    if base == "List<String>":
        return f"List<String>.from({field})"
    if base.startswith("List<"):
        inner = base[5:-1]
        if inner in ("int", "double", "String"):
            return f"List<{inner}>.from({field})"
        return f"[for (final e in {field}) e.toJson()]"
    return f"{field}.toJson()"


def needs_required(type_name: str) -> bool:
    return not type_name.endswith("?")


# Mirror the engine's additive response defaults for older local servers.
# Unexpected nulls and malformed values still fail the typed decoder.
RESPONSE_DEFAULTS = {
    "ArtModel": {"discoverable": "false"},
    "BookSummary": {"pinned": "false", "archived": "false"},
    "CloudProfile": {"activeTitleId": "''", "activeTitleName": "''"},
    "CommunityChapter": {"sourceIdentity": "''", "savedEngine": "''", "savedJob": "''"},
    "LeaderboardEntry": {
        "level": "1", "levelTitle": "''", "xp": "0", "xpToNextLevel": "0", "tier": "''",
    },
    "ReadingPreferences": {"savedModels": "const <SavedTranslationModel>[]"},
    "RepositoryReview": {"indexCount": "1", "partial": "false"},
    "RepositoryRelease": {"cachedOnly": "false"},
}


def emit_class(name: str, fields, enums) -> str:
    out = [f"class {name} {{"]
    for type_name, field in fields:
        out.append(f"  final {dart_type(type_name)} {field};")
    out.append("")
    params = []
    for type_name, field in fields:
        if needs_required(type_name):
            params.append(f"required this.{field}")
        else:
            params.append(f"this.{field}")
    if not params:
        out.append(f"  const {name}();")
    elif len(", ".join(params)) <= 76:
        out.append(f"  const {name}({{{', '.join(params)}}});")
    else:
        out.append(f"  const {name}({{")
        for param in params:
            out.append(f"    {param},")
        out.append("  });")
    out.append("")
    out.append(f"  factory {name}.fromJson(Map<String, dynamic> json) => {name}(")
    for type_name, field in fields:
        # FRB escapes Dart keywords in identifiers, not on the Serde wire.
        key = field.removesuffix("_")
        expr = from_json_expr(type_name, f"json['{key}']", "    ", enums)
        fallback = RESPONSE_DEFAULTS.get(name, {}).get(key)
        if fallback is not None:
            expr = f"json.containsKey('{key}') ? {expr} : {fallback}"
        out.append(f"    {field}: {expr},")
    out.append("  );")
    out.append("")
    out.append("  Map<String, dynamic> toJson() => {")
    for type_name, field in fields:
        out.append(f"    '{field.removesuffix('_')}': {to_json_expr(type_name, field, enums)},")
    out.append("  };")
    out.append("}")
    return "\n".join(out)


def main() -> int:
    classes = []
    enums = {}
    for source in SOURCES:
        for name, variants in parse_enums(source.read_text(encoding="utf-8")):
            if name in enums and enums[name] != variants:
                raise ValueError(f"Conflicting variants for {name}")
            enums[name] = variants
    declarations = [emit_enum(name, values) for name, values in enums.items()]
    seen = set()
    for source in SOURCES:
        for name, body in parse_classes(source):
            if name in seen:
                continue
            seen.add(name)
            fields = parse_fields(name, body)
            if not fields:
                print(f"warning: no fields parsed for {name}", file=sys.stderr)
            classes.append(emit_class(name, fields, enums))
    header = (
        "// Generated by tool/gen_http_models.py from app/lib/bridge/generated.\n"
        "// Plain JSON models used by the Flutter web HTTP client.\n"
        "// ignore_for_file: constant_identifier_names\n\n"
        "import 'dart:typed_data';\n\n"
    )
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text(header + "\n\n".join(declarations + classes) + "\n", encoding="utf-8")
    print(f"wrote {OUTPUT} ({len(classes)} classes, {len(enums)} enums)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
