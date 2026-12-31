"""Bump or verify the Omnira app version across Flutter and native manifests.

Updates the canonical version in ``app/pubspec.yaml`` and keeps the fallback
definitions in ``app/windows/runner/Runner.rc`` and
``app/lib/features/more/presentation/info_pages.dart`` synchronized.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]

PUBSPEC_REL = Path("app/pubspec.yaml")
RUNNER_RC_REL = Path("app/windows/runner/Runner.rc")
INFO_PAGES_REL = Path("app/lib/features/more/presentation/info_pages.dart")

_MAX_WIN32_PART = 65535

_PUBSPEC_RE = re.compile(
    r"^(version:\s*)(\d+)\.(\d+)\.(\d+)\+(\d+)(\r?)$",
    re.MULTILINE,
)
_RC_NUMBER_RE = re.compile(
    r"^(#define\s+VERSION_AS_NUMBER\s+)(\d+),(\d+),(\d+),(\d+)(\r?)$",
    re.MULTILINE,
)
_RC_STRING_RE = re.compile(
    r'^(#define\s+VERSION_AS_STRING\s+")(\d+\.\d+\.\d+)(")(\r?)$',
    re.MULTILINE,
)
_INFO_PAGE_RE = re.compile(
    r"(static\s+const\s+appVersion\s*=\s*String\.fromEnvironment\(\s*'APP_VERSION',\s*defaultValue:\s*')(\d+\.\d+\.\d+)(')",
    re.DOTALL,
)
_EXPLICIT_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$")


@dataclass(frozen=True)
class AppVersion:
    major: int
    minor: int
    patch: int
    build: int

    def __post_init__(self) -> None:
        for name, value in (
            ("major", self.major),
            ("minor", self.minor),
            ("patch", self.patch),
        ):
            if value < 0 or value > _MAX_WIN32_PART:
                raise ValueError(
                    f"Version {name} must be between 0 and {_MAX_WIN32_PART}, got {value}"
                )
        if self.build < 1 or self.build > _MAX_WIN32_PART:
            raise ValueError(
                f"Build number must be between 1 and {_MAX_WIN32_PART}, got {self.build}"
            )

    @property
    def name(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"

    @property
    def full(self) -> str:
        return f"{self.name}+{self.build}"

    @property
    def rc_number(self) -> str:
        return f"{self.major},{self.minor},{self.patch},{self.build}"

    def to_dict(self) -> dict[str, object]:
        return {
            "version": self.full,
            "name": self.name,
            "build": self.build,
            "tag": f"v{self.name}",
        }


def _read_text(path: Path) -> str:
    return path.read_bytes().decode("utf-8")


def _write_text(path: Path, text: str) -> None:
    path.write_bytes(text.encode("utf-8"))


def _single_match(pattern: re.Pattern[str], text: str, label: str) -> re.Match[str]:
    matches = list(pattern.finditer(text))
    if len(matches) != 1:
        raise ValueError(f"Expected exactly 1 {label} declaration, found {len(matches)}")
    return matches[0]


def read_pubspec_version(root: Path = ROOT) -> AppVersion:
    text = _read_text(root / PUBSPEC_REL)
    match = _single_match(_PUBSPEC_RE, text, str(PUBSPEC_REL.as_posix()))
    return AppVersion(
        major=int(match.group(2)),
        minor=int(match.group(3)),
        patch=int(match.group(4)),
        build=int(match.group(5)),
    )


def inspect_versions(root: Path = ROOT) -> dict[str, object]:
    canonical = read_pubspec_version(root)

    rc_text = _read_text(root / RUNNER_RC_REL)
    rc_num = _single_match(_RC_NUMBER_RE, rc_text, f"{RUNNER_RC_REL.as_posix()} VERSION_AS_NUMBER")
    rc_str = _single_match(_RC_STRING_RE, rc_text, f"{RUNNER_RC_REL.as_posix()} VERSION_AS_STRING")
    rc_version = AppVersion(
        major=int(rc_num.group(2)),
        minor=int(rc_num.group(3)),
        patch=int(rc_num.group(4)),
        build=int(rc_num.group(5)),
    )
    rc_string_value = rc_str.group(2)

    info_text = _read_text(root / INFO_PAGES_REL)
    info_match = _single_match(_INFO_PAGE_RE, info_text, f"{INFO_PAGES_REL.as_posix()} appVersion")
    info_value = info_match.group(2)

    mismatches: list[str] = []
    if rc_version != canonical:
        mismatches.append(
            f"{RUNNER_RC_REL.as_posix()} VERSION_AS_NUMBER is {rc_version.rc_number}, expected {canonical.rc_number}"
        )
    if rc_string_value != canonical.name:
        mismatches.append(
            f"{RUNNER_RC_REL.as_posix()} VERSION_AS_STRING is {rc_string_value}, expected {canonical.name}"
        )
    if info_value != canonical.name:
        mismatches.append(
            f"{INFO_PAGES_REL.as_posix()} defaultValue is {info_value}, expected {canonical.name}"
        )

    return {
        "canonical": canonical,
        "inSync": not mismatches,
        "mismatches": mismatches,
        "files": {
            PUBSPEC_REL.as_posix(): canonical.full,
            RUNNER_RC_REL.as_posix(): {
                "number": rc_version.rc_number,
                "string": rc_string_value,
            },
            INFO_PAGES_REL.as_posix(): info_value,
        },
    }


def compute_next_version(
    current: AppVersion,
    target: str,
    build_override: int | None = None,
) -> AppVersion:
    if target == "sync":
        if build_override is not None:
            raise ValueError("--build cannot be combined with 'sync'")
        return current
    if target == "major":
        build = build_override if build_override is not None else current.build + 1
        return AppVersion(current.major + 1, 0, 0, build)
    if target == "minor":
        build = build_override if build_override is not None else current.build + 1
        return AppVersion(current.major, current.minor + 1, 0, build)
    if target == "patch":
        build = build_override if build_override is not None else current.build + 1
        return AppVersion(current.major, current.minor, current.patch + 1, build)
    if target == "build":
        build = build_override if build_override is not None else current.build + 1
        return AppVersion(current.major, current.minor, current.patch, build)

    match = _EXPLICIT_RE.fullmatch(target)
    if not match:
        raise ValueError(
            "Target must be 'major', 'minor', 'patch', 'build', 'sync', or X.Y.Z[+BUILD]"
        )
    major, minor, patch = int(match.group(1)), int(match.group(2)), int(match.group(3))
    explicit_build = int(match.group(4)) if match.group(4) is not None else None
    if explicit_build is not None and build_override is not None:
        raise ValueError("Specify build either as +BUILD or with --build, not both")
    if explicit_build is not None:
        build = explicit_build
    elif build_override is not None:
        build = build_override
    else:
        build = current.build + 1
    return AppVersion(major, minor, patch, build)


def _replace_once(
    pattern: re.Pattern[str],
    text: str,
    replacement: str,
    label: str,
) -> str:
    _single_match(pattern, text, label)
    updated, count = pattern.subn(replacement, text, count=1)
    if count != 1:
        raise ValueError(f"Failed to update {label}")
    return updated


def apply_version(
    root: Path,
    version: AppVersion,
    *,
    dry_run: bool = False,
) -> list[str]:
    pubspec_path = root / PUBSPEC_REL
    rc_path = root / RUNNER_RC_REL
    info_path = root / INFO_PAGES_REL

    pubspec_old = _read_text(pubspec_path)
    rc_old = _read_text(rc_path)
    info_old = _read_text(info_path)

    pubspec_new = _replace_once(
        _PUBSPEC_RE,
        pubspec_old,
        rf"\g<1>{version.full}\g<6>",
        PUBSPEC_REL.as_posix(),
    )
    rc_new = _replace_once(
        _RC_NUMBER_RE,
        rc_old,
        rf"\g<1>{version.rc_number}\g<6>",
        f"{RUNNER_RC_REL.as_posix()} VERSION_AS_NUMBER",
    )
    rc_new = _replace_once(
        _RC_STRING_RE,
        rc_new,
        rf"\g<1>{version.name}\g<3>\g<4>",
        f"{RUNNER_RC_REL.as_posix()} VERSION_AS_STRING",
    )
    info_new = _replace_once(
        _INFO_PAGE_RE,
        info_old,
        rf"\g<1>{version.name}\g<3>",
        f"{INFO_PAGES_REL.as_posix()} appVersion",
    )

    updates = [
        (PUBSPEC_REL.as_posix(), pubspec_path, pubspec_old, pubspec_new),
        (RUNNER_RC_REL.as_posix(), rc_path, rc_old, rc_new),
        (INFO_PAGES_REL.as_posix(), info_path, info_old, info_new),
    ]
    changed = [rel for rel, _, old, new in updates if old != new]
    if not dry_run:
        for _, path, old, new in updates:
            if old != new:
                _write_text(path, new)
    return changed


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Bump or verify the Omnira app version (Flutter, Windows Runner.rc, About fallback)."
    )
    parser.add_argument(
        "target",
        nargs="?",
        help="Bump target: major, minor, patch, build, sync, or explicit X.Y.Z[+BUILD]",
    )
    parser.add_argument(
        "--build",
        type=int,
        default=None,
        help="Explicit build number override (1..65535)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify all app version files match app/pubspec.yaml and exit non-zero on drift",
    )
    parser.add_argument(
        "--show",
        action="store_true",
        help="Print the current app version without modifying files",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show the planned version change without writing files",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit machine-readable JSON output",
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=ROOT,
        help="Repository root directory (defaults to this checkout)",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    root = args.root.resolve()

    if sum(bool(x) for x in (args.target, args.check, args.show)) != 1:
        parser.error("Choose exactly one of: a bump target, --check, or --show")
    if (args.check or args.show) and (args.build is not None or args.dry_run):
        parser.error("--build and --dry-run can only be used with a bump target")

    try:
        state = inspect_versions(root)
        current: AppVersion = state["canonical"]  # type: ignore[assignment]

        if args.show:
            payload = {
                "schemaVersion": 1,
                "command": "show",
                "current": current.to_dict(),
                "inSync": state["inSync"],
                "mismatches": state["mismatches"],
            }
            if args.json:
                print(json.dumps(payload, indent=2))
            else:
                print(current.full)
            return 0

        if args.check:
            payload = {
                "schemaVersion": 1,
                "command": "check",
                "current": current.to_dict(),
                "inSync": state["inSync"],
                "mismatches": state["mismatches"],
                "files": state["files"],
            }
            if args.json:
                print(json.dumps(payload, indent=2))
            elif state["inSync"]:
                print(f"OK: app version {current.full} is synchronized across all files.")
            else:
                print(
                    f"Version drift detected (app/pubspec.yaml is {current.full}):",
                    file=sys.stderr,
                )
                for mismatch in state["mismatches"]:  # type: ignore[union-attr]
                    print(f"  - {mismatch}", file=sys.stderr)
            return 0 if state["inSync"] else 1

        next_version = compute_next_version(current, args.target, args.build)
        changed = apply_version(root, next_version, dry_run=args.dry_run)
        payload = {
            "schemaVersion": 1,
            "command": "bump",
            "previous": current.to_dict(),
            "current": next_version.to_dict(),
            "dryRun": args.dry_run,
            "changedFiles": changed,
        }
        if args.json:
            print(json.dumps(payload, indent=2))
        else:
            prefix = "[dry-run] " if args.dry_run else ""
            print(f"{prefix}{current.full} -> {next_version.full} (tag v{next_version.name})")
            if changed:
                for rel in changed:
                    print(f"  updated {rel}")
            else:
                print("  no files changed")
        return 0
    except (ValueError, OSError) as exc:
        if args.json:
            print(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "status": "error",
                        "message": str(exc),
                    },
                    indent=2,
                )
            )
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
