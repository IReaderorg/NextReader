"""Start only the standalone UI catalog on an explicitly supported preview target."""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CATALOG = "app/playground/catalog.dart"
TARGET = "playground/main.dart"
DEVICES = ("chrome", "edge", "windows", "web-server")


def components(text):
    """Use the same reviewed Dart enum for launch, documentation and tests."""
    catalog = re.search(r"\benum\s+Story\s*\{([^;}]*)[;}]", text)
    if not catalog:
        raise ValueError("Missing component catalog")
    entry = re.compile(
        r"""\s*\w+\(\s*['"]([a-z0-9][a-z0-9-]{0,80})['"]\s*,\s*Section\.(\w+)\s*,?\s*\)\s*(?:,|$)"""
    )
    items = defaultdict(list)
    seen = set()
    body = catalog[1].strip()
    offset = 0
    while offset < len(body):
        match = entry.match(body, offset)
        if not match or match[1] in seen or len(seen) >= 512:
            raise ValueError("Duplicate or invalid component ID")
        items[match[2]].append(match[1])
        seen.add(match[1])
        offset = match.end()
    if not seen:
        raise ValueError("Empty catalog")
    return dict(items)


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError


def main(argv):
    try:
        sections = components((ROOT / CATALOG).read_text(encoding="utf-8"))
        choices = sorted(key for keys in sections.values() for key in keys)
        parser = _Parser(prog="dev playground", description=__doc__, allow_abbrev=False)
        parser.add_argument("--device", choices=DEVICES, default="chrome")
        parser.add_argument("--story", choices=choices)
        parser.add_argument("--dry-run", action="store_true")
        parser.add_argument("--json", action="store_true")
        args = parser.parse_args(argv)
        if args.json and not args.dry_run:
            raise ValueError
        if args.dry_run:
            plan = {"schemaVersion": 1, "status": "planned", "target": TARGET,
                    "device": args.device, "story": args.story}
            print(json.dumps(plan, sort_keys=True) if args.json else
                  f"Preview {args.story or 'catalog'} on {args.device} using {TARGET}")
            return 0
        flutter = shutil.which("flutter")
        if not flutter:
            raise OSError
        app = ROOT / "app"
        if not (app / ".dart_tool/package_config.json").is_file():
            get = subprocess.run([flutter, "pub", "get", "--enforce-lockfile"], cwd=app)
            if get.returncode:
                return get.returncode
        command = [flutter, "run", "--no-pub", "-d", args.device, "-t", TARGET]
        if args.story:
            command.append("--dart-define=NEXTREADER_STORY=" + args.story)
        return subprocess.run(command, cwd=app).returncode
    except KeyboardInterrupt:
        return 130
    except (OSError, ValueError):
        if "--json" in argv:
            print(json.dumps({"schemaVersion": 1, "status": "error", "code": "playground"}))
        else:
            print("Check the Flutter installation, catalog and playground --help. Use --json with --dry-run.",
                  file=sys.stderr)
        return 2
