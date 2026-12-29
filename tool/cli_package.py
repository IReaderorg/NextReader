"""Verify the source author executable or package the Omnira CLI for this host."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from terminal import build, ENGINE, release_roots, rust_target

ROOT = ENGINE.parent
EXECUTABLES = {"omnira", "omnira.exe"}
GUIDES = [
    "cli-reference.md", "cli-contract.md", "fixtures.md", "benchmarking.md",
    "services.md", "library-cli.md", "transfer-cli.md", "source-cli.md", "update-cli.md",
    "diagnostics.md", "scenarios.md", "reproductions.md", "fixture-snapshots.md",
    "dev-metrics.md", "integrations-cli.md",
]


def _publish(source: Path, target: Path):
    # The temporary and final names share a volume. Both paths refuse an
    # existing destination even if a concurrent packager won the race.
    if os.name == "nt":
        source.rename(target)
    else:
        os.link(source, target)


def _check_binary(stream):
    try:
        roots = release_roots()
    except (OSError, RuntimeError, ValueError):
        raise ValueError("Cannot verify CLI build roots") from None
    check_binary_paths(stream, roots)


def check_binary_paths(stream, roots):
    try:
        roots = tuple(roots)
        if not roots or any(not root.is_absolute() or not root.name for root in roots):
            raise ValueError
        needles = {path.encode(encoding).lower() for root in roots
                   for path in (root.as_posix(), root.as_posix().replace("/", "//"), root.as_uri())
                   for encoding in ("utf-8", "utf-16le")}
    except (OSError, RuntimeError, ValueError):
        raise ValueError("Cannot verify CLI build roots") from None

    # Match mixed Windows separators and paths split across read boundaries.
    overlap = max(map(len, needles)) - 1
    tail = b""
    while chunk := stream.read(128 * 1024):
        data = tail + chunk.replace(b"\\", b"/").lower()
        if any(needle in data for needle in needles):
            raise ValueError("Private build path in CLI executable")
        tail = data[-overlap:]


def package(output: Path, name: str, files: dict[str, Path]) -> Path:
    if not re.fullmatch(r"[a-zA-Z0-9._-]+", name):
        raise ValueError("Invalid artifact name")
    for entry, source in files.items():
        relative = PurePosixPath(entry)
        if (relative.is_absolute() or ".." in relative.parts or str(relative) != entry
                or "\\" in entry or ":" in entry or source.is_symlink() or not source.is_file()):
            raise ValueError("Invalid package member")
    output.mkdir(parents=True, exist_ok=True)
    artifact = output / f"{name}.zip"
    checksum = artifact.with_suffix(".zip.sha256")
    if os.path.lexists(artifact) or os.path.lexists(checksum):
        raise FileExistsError("Choose a fresh output directory")
    with tempfile.TemporaryDirectory(dir=output) as temp:
        staged = Path(temp) / artifact.name
        with ZipFile(staged, "x") as archive:
            for entry, source in sorted(files.items()):
                member = ZipInfo(entry)
                member.create_system = 3
                member.compress_type = ZIP_DEFLATED
                mode = 0o755 if entry in EXECUTABLES else 0o644
                member.external_attr = (stat.S_IFREG | mode) << 16
                with source.open("rb") as src, archive.open(member, "w") as dest:
                    shutil.copyfileobj(src, dest, length=128 * 1024)
        with ZipFile(staged) as check:
            if check.testzip() is not None or sorted(check.namelist()) != sorted(files):
                raise ValueError("Archive verification failed")
            binaries = EXECUTABLES.intersection(files)
            if len(binaries) != 1:
                raise ValueError("Expected one CLI executable")
            with check.open(binaries.pop()) as executable:
                _check_binary(executable)
        with staged.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        record = Path(temp) / checksum.name
        record.write_text(f"{digest}  {artifact.name}\n", encoding="ascii", newline="\n")
        _publish(staged, artifact)
        _publish(record, checksum)
    return artifact


def check_dependencies():
    for package_name, forbidden in (
        ("omnira_cli", {"flutter_rust_bridge", "tao", "wry"}),
        ("omnira_source_cli", {"flutter_rust_bridge", "tao", "wry", "omnira_cli", "omnira_server"}),
        ("omnira_engine", {"clap", "ctrlc", "omnira_cli", "omnira_server"}),
    ):
        result = subprocess.check_output(
            ["cargo", "tree", "--locked", "-p", package_name, "--edges", "normal",
             "--prefix", "none", "--format", "{p}"], cwd=ENGINE, text=True)
        names = {line.split()[0] for line in result.splitlines() if line}
        if package_name not in names or names & forbidden:
            raise RuntimeError("Unexpected CLI or mobile dependency")


def _probe(binary: Path, work: Path, *args):
    env = dict(os.environ, OMNIRA_DATA_DIR=str(work / "library"),
               OMNIRA_DEV_HOME=str(work / "dev"))
    result = subprocess.run([binary, "--json", "--quiet", *args], env=env, cwd=work,
                            check=True, capture_output=True, timeout=60)
    reply = json.loads(result.stdout)
    if reply.get("version") != 1 or reply.get("ok") is not True:
        raise RuntimeError("Unexpected CLI response")
    return reply["result"]


def _source_tool(binary: Path):
    try:
        with binary.open("rb") as stream:
            _check_binary(stream)
            stream.seek(0)
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
            size = os.fstat(stream.fileno()).st_size
        result = subprocess.run([binary, "--version", "--json"], check=True,
                                capture_output=True, stdin=subprocess.DEVNULL, timeout=60)
        report = json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, UnicodeError, json.JSONDecodeError):
        raise ValueError("Source author verification failed") from None
    expected = {"name": "omnira-source", "version": "0.1.0", "protocol": 1, "abi": 1}
    required = {"new", "build", "test", "inspect", "compare", "run", "package", "validate",
                "selector", "docs", "popular", "search", "details", "chapters", "chapter"}
    if (not isinstance(report, dict)
            or any(type(report.get(k)) is not type(v) or report[k] != v for k, v in expected.items())
            or type(report.get("packageVariants")) is not int or report["packageVariants"] != 1
            or not isinstance(report.get("commands"), list)
            or not all(isinstance(cmd, str) and cmd.strip() for cmd in report["commands"])
            or not required.issubset(report["commands"])):
        raise ValueError("Incompatible source author executable")
    return dict(expected, binaryBytes=size, sha256=digest, verified=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--output", type=Path, default=ROOT / ".local/packages")
    mode.add_argument("--source", action="store_true",
                      help="Build and verify the standalone source author executable without archiving it.")
    parser.add_argument("--package-only", action="store_true",
                        help="Build the release archive without running dependency or executable tests.")
    args = parser.parse_args()
    if args.package_only and args.source:
        parser.error("--package-only cannot be used with --source")
    if not args.package_only:
        check_dependencies()
    if args.source:
        print(json.dumps(_source_tool(build(release=True, source=True))))
        return
    binary = build(release=True)
    notices = "app/assets/licenses/native/Rust.txt"
    files = {binary.name: binary, "LICENSE": ROOT / "LICENSE", "NOTICE.md": ROOT / "NOTICE.md",
             notices: ROOT / notices}
    files.update({guide: ROOT / "docs/engineering" / guide for guide in GUIDES})
    if args.package_only:
        import tomllib
        manifest = tomllib.loads((ENGINE / "cli/Cargo.toml").read_text("utf-8"))
        name = f"omnira-cli-{manifest['package']['version']}-{rust_target(os.environ)}"
        artifact = package(args.output, name, files)
        print(json.dumps({"version": 1, "archive": artifact.name, "verified": False}))
        return
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        identity = _probe(binary, work, "doctor")
        name = f"omnira-cli-{identity['version']}-{identity['platform']}"
        artifact = package(args.output, name, files)
        with ZipFile(artifact) as archive:
            executable = Path(archive.extract(binary.name, work))
        executable.chmod(0o755)
        if _probe(executable, work, "doctor") != identity or (work / "library").exists():
            raise RuntimeError("The installed CLI touched the default library")
        _probe(executable, work, "dev", "contracts", "verify")
    print(json.dumps({"version": 1, "archive": artifact.name, "binaryBytes": binary.stat().st_size,
                      "archiveBytes": artifact.stat().st_size, "verified": True}))


if __name__ == "__main__":
    main()
