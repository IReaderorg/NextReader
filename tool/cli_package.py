"""Create and verify a local Omnira CLI archive for the current host."""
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

from terminal import build, ENGINE

ROOT = ENGINE.parent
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
                mode = 0o755 if entry in ("nextreader", "nextreader.exe") else 0o644
                member.external_attr = (stat.S_IFREG | mode) << 16
                with source.open("rb") as src, archive.open(member, "w") as dest:
                    shutil.copyfileobj(src, dest, length=128 * 1024)
        with ZipFile(staged) as check:
            if check.testzip() is not None or sorted(check.namelist()) != sorted(files):
                raise ValueError("Archive verification failed")
        with staged.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        record = Path(temp) / checksum.name
        record.write_text(f"{digest}  {artifact.name}\n", encoding="ascii", newline="\n")
        _publish(staged, artifact)
        _publish(record, checksum)
    return artifact


def check_dependencies():
    for package_name, forbidden in (
        ("nextreader_cli", {"flutter_rust_bridge", "tao", "wry"}),
        ("nextreader_engine", {"clap", "ctrlc", "nextreader_cli", "nextreader_server"}),
    ):
        result = subprocess.check_output(
            ["cargo", "tree", "--locked", "-p", package_name, "--edges", "normal",
             "--prefix", "none", "--format", "{p}"], cwd=ENGINE, text=True)
        names = {line.split()[0] for line in result.splitlines() if line}
        if package_name not in names or names & forbidden:
            raise RuntimeError("Unexpected CLI or mobile dependency")


def _probe(binary: Path, work: Path, *args):
    env = dict(os.environ, NEXTREADER_DATA_DIR=str(work / "library"),
               NEXTREADER_DEV_HOME=str(work / "dev"))
    result = subprocess.run([binary, "--json", "--quiet", *args], env=env, cwd=work,
                            check=True, capture_output=True, timeout=60)
    reply = json.loads(result.stdout)
    if reply.get("version") != 1 or reply.get("ok") is not True:
        raise RuntimeError("Unexpected CLI response")
    return reply["result"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / ".local/packages")
    args = parser.parse_args()
    check_dependencies()
    binary = build(release=True)
    notices = "app/assets/licenses/native/Rust.txt"
    files = {binary.name: binary, "LICENSE": ROOT / "LICENSE", "NOTICE.md": ROOT / "NOTICE.md",
             notices: ROOT / notices}
    files.update({guide: ROOT / "docs/engineering" / guide for guide in GUIDES})
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        identity = _probe(binary, work, "doctor")
        name = f"nextreader-cli-{identity['version']}-{identity['platform']}"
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
