"""Package the Windows reader and sign the complete GitHub release set."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
SUPABASE_ROLES = (
    "AUTH",
    "READING",
    "LIBRARY",
    "BOOK_REVIEWS",
    "CHAPTER_REVIEWS",
    "BADGES",
    "ANALYTICS",
)
COMMUNITY_PROXY_KEY = "COMMUNITY_PROXY_URL"
ANDROID_RELEASE_ABIS = (
    ("arm64-v8a", "arm64"),
    ("armeabi-v7a", "armeabi-v7a"),
    ("x86_64", "x86_64"),
)


def _https_url(name, raw):
    value = raw.strip()
    if not value:
        raise ValueError(f"Missing release secret {name}")
    if (not value.startswith("https://") or len(value) > 2048
            or any(ch.isspace() or ord(ch) < 32 or ord(ch) == 127 for ch in value)
            or any(ch in value for ch in ("\\", "@", "?", "#"))):
        raise ValueError(f"Invalid public HTTPS URL in release secret {name}")
    host = value.removeprefix("https://").split("/", 1)[0]
    if not host or "." not in host:
        raise ValueError(f"Invalid public HTTPS URL in release secret {name}")
    return value


def _public_key(name, raw):
    value = raw.strip()
    if not value:
        raise ValueError(f"Missing release secret {name}")
    if (len(value) > 16 * 1024
            or any(ord(ch) <= 32 or ord(ch) >= 127 for ch in value)
            or value.startswith("sb_secret_")
            or value.lower() == "service_role"):
        raise ValueError(f"Invalid public client key in release secret {name}")
    parts = value.split(".")
    if len(parts) >= 2:
        padded = parts[1] + "=" * (-len(parts[1]) % 4)
        try:
            claims = json.loads(base64.urlsafe_b64decode(padded.encode("ascii")))
        except (ValueError, UnicodeDecodeError):
            claims = None
        if isinstance(claims, dict):
            role = claims.get("role")
            if (role is not None and role != "anon") or "sub" in claims:
                raise ValueError(f"Release secret {name} must be a public anon key")
    return value


def write_defines(output, env=None):
    source = os.environ if env is None else env
    destination = Path(output).resolve()
    if destination.is_relative_to(ROOT.resolve()):
        raise ValueError("Write release defines outside the repository tree")
    values = {}
    for role in SUPABASE_ROLES:
        url_key = f"SUPABASE_{role}_URL"
        anon_key = f"SUPABASE_{role}_KEY"
        values[url_key] = _https_url(url_key, source.get(url_key, ""))
        values[anon_key] = _public_key(anon_key, source.get(anon_key, ""))
    values[COMMUNITY_PROXY_KEY] = _https_url(COMMUNITY_PROXY_KEY, source.get(COMMUNITY_PROXY_KEY, ""))
    single_url = source.get("SUPABASE_URL", "").strip()
    single_key = source.get("SUPABASE_ANON_KEY", "").strip()
    if single_url or single_key:
        values["SUPABASE_URL"] = _https_url("SUPABASE_URL", single_url)
        values["SUPABASE_ANON_KEY"] = _public_key("SUPABASE_ANON_KEY", single_key)
    plugin_repo = source.get("PLUGIN_REPO_URL", "").strip()
    if plugin_repo:
        values["PLUGIN_REPO_URL"] = _https_url("PLUGIN_REPO_URL", plugin_repo)
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(json.dumps(values, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
    return destination


def check_tag(tag, manifest):
    version = re.search(r"^version: (\d+\.\d+\.\d+)\+\d+$", manifest, re.MULTILINE)
    if not version or not re.fullmatch(r"v" + re.escape(version[1]) + r"(?:-(?:alpha|beta|rc)\.\d+)?", tag):
        raise ValueError("Expected a vX.Y.Z tag matching app/pubspec.yaml, optionally with -rc.N, -alpha.N or -beta.N")


def release_tag(ref, requested, manifest):
    if ref == "refs/heads/main":
        tag = requested
    elif ref.startswith("refs/tags/"):
        tag = ref.removeprefix("refs/tags/")
        if requested and requested != tag:
            raise ValueError("The requested tag must match the selected tag")
    else:
        raise ValueError("Select main or a release tag")
    check_tag(tag, manifest)
    return tag


_WINDOWS_RUNTIME = {
    "omnira.exe", "flutter_windows.dll", "omnira_engine.dll", "THIRD_PARTY_NOTICES.txt",
    "WebView2Loader.dll", "flutter_inappwebview_windows_plugin.dll",
    "url_launcher_windows_plugin.dll", "local_auth_windows_plugin.dll",
    "data/app.so", "data/icudtl.dat", "data/flutter_assets/NOTICES.Z",
    "data/flutter_assets/NativeAssetsManifest.json", "data/flutter_assets/FontManifest.json",
    "data/flutter_assets/AssetManifest.bin",
}


def _windows_files(folder):
    # Inspect a directory before walking it. On Windows a junction can point
    # outside the bundle even when is_symlink() is false.
    def inspect(path):
        info = path.lstat()
        if (stat.S_ISLNK(info.st_mode) or
                getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
            raise ValueError("Linked Windows release input")
        return info

    pending = [folder]
    files = {}
    while pending:
        directory = pending.pop()
        if not stat.S_ISDIR(inspect(directory).st_mode):
            raise ValueError("Invalid Windows runtime directory")
        for path in directory.iterdir():
            if (directory == folder and path.name not in _WINDOWS_RUNTIME
                    and path.name not in {"data", "native_assets.json"} and path.suffix != ".dll"):
                continue
            info = inspect(path)
            name = path.relative_to(folder).as_posix()
            leaf = path.name.casefold()
            if (leaf.startswith(".") or "\\" in leaf or ":" in leaf or leaf.endswith((" ", "."))
                    or leaf in {"tests", "test", "integration_test", "playground", "debug",
                                "vault.json", "credentials.json", "cookies.txt", "key.properties"}
                    or re.search(r"(?:^|[._-])(?:verification|fixtures?|test[_-]?(?:assets|data))(?:$|[._-])", leaf)
                    or re.search(r"\.(?:pdb|symbols|lib|jks|keystore|pfx|pem|key|p12|dpapi|dmp|log|env|"
                                 r"wasm(?:\.gz)?|(?:db|sqlite3?)(?:-wal|-shm|-journal)?)$", leaf)
                    or (directory != folder and path.suffix.lower() in {".exe", ".dll"})):
                raise ValueError("Unexpected development or private file in Windows assets")
            if stat.S_ISDIR(info.st_mode) and (directory != folder or name == "data"):
                pending.append(path)
            elif (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                  or (name in _WINDOWS_RUNTIME and not info.st_size)):
                raise ValueError("Invalid Windows runtime file")
            else:
                files[name] = path
    if not _WINDOWS_RUNTIME.issubset(files):
        raise ValueError(f"Missing Windows runtime files: {_WINDOWS_RUNTIME - files.keys()}")
    for name in ("LICENSE", "NOTICE.md"):
        path = ROOT / name
        info = inspect(path)
        if not stat.S_ISREG(info.st_mode) or not info.st_size:
            raise ValueError("Invalid release notice")
        files[name] = path
    return files


def windows(folder, archive):
    from cli_package import _publish, check_binary_paths

    if os.path.lexists(archive):
        raise FileExistsError("Choose a fresh Windows archive")
    files = _windows_files(folder)
    with tempfile.TemporaryDirectory(dir=archive.parent) as temp:
        staged = Path(temp) / archive.name
        with ZipFile(staged, "x", ZIP_DEFLATED) as bundle:
            for name, path in sorted(files.items()):
                bundle.write(path, name)
        with ZipFile(staged) as bundle:
            if sorted(bundle.namelist()) != sorted(files) or bundle.testzip() is not None:
                raise ValueError("Invalid Windows release archive")
            for name, path in files.items():
                if path.suffix.lower() in {".dll", ".exe", ".so"}:
                    with bundle.open(name) as stream:
                        check_binary_paths(stream, (Path.home(),))
        _publish(staged, archive)


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def cli_archives(folder):
    archives = sorted(folder.glob("omnira-cli-*.zip"))
    required = {"pc-windows-msvc", "unknown-linux-gnu"}
    hosts = {host for host in required | {"apple-darwin"}
             if any(p.name.endswith(f"-{host}.zip") for p in archives)}
    if not required <= hosts or len(archives) != len(hosts):
        raise ValueError("Require Windows and Linux CLI archives and at most one macOS archive")
    for path in archives:
        if not re.fullmatch(r"omnira-cli-[\w.-]+\.zip", path.name, re.ASCII):
            raise ValueError("Unexpected archive name")
        if path.with_suffix(".zip.sha256").read_text("ascii").split()[0] != digest(path):
            raise ValueError("CLI archive digest mismatch")
    return archives


def android_apks(dist, tag):
    return [dist / f"Omnira-{tag}-android-{label}.apk" for _, label in ANDROID_RELEASE_ABIS]


def sign_android_release(inputs, dist, tag):
    for name in ("ANDROID_KEYSTORE_BASE64", "ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_PASSWORD",
                 "ANDROID_KEY_ALIAS"):
        if not os.environ.get(name):
            raise ValueError(f"Missing Android release secret {name}")
    sources = []
    for abi, _ in ANDROID_RELEASE_ABIS:
        source = inputs / f"app-{abi}-release.apk"
        if not source.is_file():
            raise ValueError(f"Missing Android release APK for {abi}: {source.name}")
        sources.append(source)
    outputs = android_apks(dist, tag)
    dist.mkdir(parents=True, exist_ok=True)
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools"
    sdk = max((p for p in tools.iterdir() if re.fullmatch(r"\d+\.\d+\.\d+", p.name)),
              key=lambda p: tuple(map(int, p.name.split("."))))
    signer = sdk / ("apksigner.bat" if os.name == "nt" else "apksigner")
    align = sdk / ("zipalign.exe" if os.name == "nt" else "zipalign")
    # Keep the keystore out of child environments and only pass passwords to sign.
    sign_env = os.environ.copy()
    encoded = sign_env.pop("ANDROID_KEYSTORE_BASE64")
    alias = sign_env.pop("ANDROID_KEY_ALIAS")
    verify_env = sign_env.copy()
    del verify_env["ANDROID_KEYSTORE_PASSWORD"], verify_env["ANDROID_KEY_PASSWORD"]
    with tempfile.TemporaryDirectory() as work:
        store = Path(work) / "release.jks"
        store.write_bytes(base64.b64decode("".join(encoded.split()), validate=True))
        for source, output in zip(sources, outputs, strict=True):
            subprocess.run([signer, "sign", "--ks", store, "--ks-key-alias", alias,
                            "--ks-pass", "env:ANDROID_KEYSTORE_PASSWORD", "--key-pass", "env:ANDROID_KEY_PASSWORD",
                            "--v4-signing-enabled", "false", "--out", output, source], check=True, env=sign_env)
            subprocess.run([signer, "verify", "--verbose", output], check=True, env=verify_env)
            subprocess.run([align, "-c", "-P", "16", "4", output], check=True, env=verify_env)
    return outputs


def sign_assets(folder, packages, key, public):
    sums = folder / "SHA256SUMS"
    sums.write_text("".join(f"{digest(p)}  {p.name}\n" for p in sorted(packages)),
                    encoding="ascii", newline="\n")
    with tempfile.TemporaryDirectory() as work:
        private = Path(work) / "key"
        private.write_bytes(key)
        for path in [*packages, sums]:
            signature = folder / (path.name + ".sig")
            subprocess.run(["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", private,
                            "-in", path, "-out", signature], check=True)
            subprocess.run(["openssl", "pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", public,
                            "-in", path, "-sigfile", signature], check=True, stdout=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "defines", "windows", "android", "sign"])
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    action = args.action
    if action == "defines":
        if not args.out:
            raise ValueError("Pass --out outside the repository tree for release defines")
        write_defines(args.out)
        return
    tag = release_tag(os.environ["GITHUB_REF"], os.environ.get("REQUESTED_TAG", ""),
                      (ROOT / "app/pubspec.yaml").read_text("utf-8"))
    if action == "check":
        print(tag)
        return
    win = f"Omnira-{tag}-windows-x64.zip"
    dist = ROOT / "dist"
    inputs = ROOT / "packages"
    if action == "windows":
        windows(ROOT / "app/build/windows/x64/runner/Release", ROOT / win)
    elif action == "android":
        sign_android_release(inputs, dist, tag)
    elif action == "sign":
        key = os.environ.pop("RELEASE_ED25519_PRIVATE_KEY").encode("ascii")
        if not key:
            raise ValueError("Missing RELEASE_ED25519_PRIVATE_KEY")
        packages = android_apks(dist, tag)
        missing = [path.name for path in packages if not path.is_file()]
        if missing:
            raise ValueError(f"Missing signed Android release APKs: {', '.join(missing)}")
        for path in [inputs / win, *cli_archives(inputs)]:
            packages.append(Path(shutil.copyfile(path, dist / path.name)))
        sign_assets(dist, packages, key, ROOT / "release-signing.pub")


if __name__ == "__main__":
    main()
