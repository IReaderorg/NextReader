"""Receipts from the project launcher. No executable lookup by name or user-supplied path."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat

from owned_files import UnsafePath, atomic_record, directory, plain, read_record
from web_build import files, fingerprint


CLI_NAME = "nextreader.exe" if os.name == "nt" else "nextreader"
_OWNER = "nextreader.warm.cli.v1"
_RECEIPT = ".local/build/cli-warm.json"


def existing(root, *names):
    for name in names:
        root = root / name
        if not plain(root, directory=True):
            return False
    return True


def digest(*values):
    return hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest()


def _sources(base, folders):
    watched = []
    for folder in folders:
        crate = base / folder
        if not existing(base, folder, "src") or not plain(crate / "Cargo.toml"):
            raise UnsafePath
        watched.append(crate / "Cargo.toml")
        watched.extend(files(crate / "src"))
        if plain(crate / "build.rs"):
            watched.append(crate / "build.rs")
    return watched


def server_inputs(root):
    """Rust inputs shared by the server and CLI, including local crate dependencies."""
    base = root / "engine"
    if not plain(base, directory=True) or not plain(base / "Cargo.lock"):
        raise UnsafePath
    watched = [base / "Cargo.lock", *_sources(base, ("", "server", "source_host", "source_sdk"))]
    for folder in (root, base):
        for name in ("rust-toolchain.toml", "rust-toolchain"):
            if plain(folder / name):
                watched.append(folder / name)
        if plain(folder / ".cargo", directory=True):
            watched.extend(p for p in (folder / ".cargo/config.toml", folder / ".cargo/config") if plain(p))
    flags = {key: os.getenv(key) for key in ("RUSTFLAGS", "RUSTUP_TOOLCHAIN", "CARGO_BUILD_TARGET",
             "CARGO_ENCODED_RUSTFLAGS", "CARGO_PROFILE_DEV_DEBUG", "RUSTC", "RUSTC_WRAPPER")}
    return digest("rust-dev-v1", fingerprint(root, watched), flags)


def inputs(root, server=None):
    shared = server or server_inputs(root)
    return digest(shared, fingerprint(root, _sources(root / "engine", ("cli",))))


def _identity(root, binary, isolated):
    parts = binary.relative_to(root).parts
    # Cargo can hard-link this executable to its own deps/ directory. It is
    # never modified here. Reject links and reparse points along the path.
    if isolated:
        allowed = parts == (".local", "workspaces", isolated.name, "cargo", "debug", CLI_NAME)
    else:
        allowed = (len(parts) == 4 and parts[-2:] == ("debug", CLI_NAME)
                   and (parts[:2] == ("engine", "target") or (
                       parts[0] == ".local" and re.fullmatch(r"[a-zA-Z0-9_-]*target", parts[1]))))
    if not allowed or not existing(root, *parts[:-1]):
        raise UnsafePath
    meta = binary.lstat()
    if (not stat.S_ISREG(meta.st_mode) or not 0 < meta.st_size <= 512 * 1024 * 1024
            or getattr(meta, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
        raise UnsafePath
    with binary.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _receipt(root, isolated):
    if isolated:
        if (isolated.parent != root / ".local/workspaces"
                or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,47}", isolated.name)
                or not existing(root, ".local", "workspaces", isolated.name, "cargo")):
            raise UnsafePath
        path = isolated / "cargo/cli-warm.json"
    else:
        path = root / _RECEIPT
        if not existing(root, ".local", "build"):
            return path, None
    if not plain(path):
        return path, None
    data = read_record(path, 1024)
    if (not isinstance(data, dict) or set(data) != {"owner", "inputs", "sha256", "artifact"}
            or data["owner"] != _OWNER or not isinstance(data["artifact"], str)
            or not all(isinstance(data[key], str) and re.fullmatch("[0-9a-f]{64}", data[key])
                       for key in ("inputs", "sha256"))):
        raise UnsafePath
    return path, data


def remember(root, binary, before):
    """Only the artifact selected by Cargo's successful compiler-artifact event."""
    if before != inputs(root):
        return
    worker = Path(os.getenv("NEXTREADER_DEV_HOME", "")).parent
    isolated = worker if binary.parent == worker / "cargo/debug" else None
    signature = _identity(root, binary, isolated)
    path, _ = _receipt(root, isolated)  # Keep foreign or damaged metadata intact.
    if not isolated:
        directory(root, ".local", "build")
    atomic_record(path, {"owner": _OWNER, "inputs": before, "sha256": signature,
                         "artifact": binary.relative_to(root).as_posix()})


def verified(root, key, isolated=None):
    _, record = _receipt(root, isolated)
    if not record or record.get("inputs") != key:
        return None
    binary = root / Path(record["artifact"])
    if record.get("sha256") != _identity(root, binary, isolated):
        return None
    return binary


def gradle_cache(root):
    """A matching project cache can save work. Gradle still owns task and daemon selection."""
    path = root / "app/android"
    if not existing(root, "app", "android", "gradle", "wrapper"):
        return False
    wrapper = path / "gradle/wrapper/gradle-wrapper.properties"
    if not plain(wrapper):
        return False
    with wrapper.open("rb") as stream:
        contents = stream.read(8193)
    if len(contents) > 8192:
        return False
    urls = re.findall(r"^distributionUrl=([^\r\n]+)", contents.decode("utf-8"), flags=re.M)
    match = re.fullmatch(r"https\\?://services\.gradle\.org/distributions/gradle-"
                         r"([0-9]+\.[0-9]+(?:\.[0-9]+)?)-(?:all|bin)\.zip", urls[0]) if len(urls) == 1 else None
    if not match or not existing(path, ".gradle", match[1]):
        return False
    scripts = [wrapper, *(path / name for name in ("settings.gradle.kts", "build.gradle.kts",
               "gradle.properties", "gradle/libs.versions.toml"))]
    if plain(path / "app", directory=True):
        scripts.append(path / "app/build.gradle.kts")
    latest = max(file.stat().st_mtime_ns for file in scripts if plain(file))
    cache = path / ".gradle" / match[1]
    for part in ("fileHashes", "executionHistory"):
        record = cache / part / (part + ".bin")
        if (not existing(cache, part) or not plain(record) or not record.stat().st_size
                or record.stat().st_mtime_ns < latest):
            return False
    return True
