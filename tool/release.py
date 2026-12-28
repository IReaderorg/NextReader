"""Package the Windows reader and sign the complete GitHub release set."""
import argparse
import base64
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]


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


def windows(folder, archive):
    required = {"omnira.exe", "flutter_windows.dll", "omnira_engine.dll",
                "data/app.so", "THIRD_PARTY_NOTICES.txt"}
    files = {path.name: path for path in folder.iterdir()
             if path.is_file() and (path.name in required or path.suffix == ".dll"
                                    or path.name == "native_assets.json")}
    files.update({path.relative_to(folder).as_posix(): path
                  for path in (folder / "data").rglob("*") if path.is_file()})
    if not required.issubset(files):
        raise ValueError(f"Missing Windows runtime files: {required - files.keys()}")
    files.update({name: ROOT / name for name in ("LICENSE", "NOTICE.md")})
    with ZipFile(archive, "x", ZIP_DEFLATED) as bundle:
        for name, path in sorted(files.items()):
            if (path.suffix.lower() in {".pdb", ".lib", ".jks", ".keystore", ".pfx", ".pem", ".db"}
                    or {"fixtures", "integration_test", "playground"}.intersection(Path(name).parts)):
                raise ValueError("Unexpected development or private file in Windows assets")
            bundle.write(path, name)


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def cli_archives(folder):
    archives = sorted(folder.glob("omnira-cli-*.zip"))
    for host in ("pc-windows-msvc", "unknown-linux-gnu", "apple-darwin"):
        if len(archives) != 3 or sum(p.name.endswith(f"-{host}.zip") for p in archives) != 1:
            raise ValueError("Require one verified CLI archive per host")
    for path in archives:
        if not re.fullmatch(r"omnira-cli-[\w.-]+\.zip", path.name, re.ASCII):
            raise ValueError("Unexpected archive name")
        if path.with_suffix(".zip.sha256").read_text("ascii").split()[0] != digest(path):
            raise ValueError("CLI archive digest mismatch")
    return archives


def sign_apk(source, output):
    for name in ("ANDROID_KEYSTORE_BASE64", "ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_PASSWORD",
                 "ANDROID_KEY_ALIAS"):
        if not os.environ.get(name):
            raise ValueError(f"Missing Android release secret {name}")
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools"
    sdk = max((p for p in tools.iterdir() if re.fullmatch(r"\d+\.\d+\.\d+", p.name)),
              key=lambda p: tuple(map(int, p.name.split("."))))
    signer = sdk / ("apksigner.bat" if os.name == "nt" else "apksigner")
    align = sdk / ("zipalign.exe" if os.name == "nt" else "zipalign")
    with tempfile.TemporaryDirectory() as work:
        store = Path(work) / "release.jks"
        encoded = os.environ.pop("ANDROID_KEYSTORE_BASE64")
        store.write_bytes(base64.b64decode("".join(encoded.split()), validate=True))
        subprocess.run([signer, "sign", "--ks", store, "--ks-key-alias", os.environ["ANDROID_KEY_ALIAS"],
                        "--ks-pass", "env:ANDROID_KEYSTORE_PASSWORD", "--key-pass", "env:ANDROID_KEY_PASSWORD",
                        "--v4-signing-enabled", "false", "--out", output, source], check=True)
    subprocess.run([signer, "verify", "--verbose", output], check=True)
    subprocess.run([align, "-c", "-P", "16", "4", output], check=True)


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
    parser.add_argument("action", choices=["check", "windows", "android", "sign"])
    action = parser.parse_args().action
    tag = release_tag(os.environ["GITHUB_REF"], os.environ.get("REQUESTED_TAG", ""),
                      (ROOT / "app/pubspec.yaml").read_text("utf-8"))
    if action == "check":
        print(tag)
        return
    win = f"Omnira-{tag}-windows-x64.zip"
    dist = ROOT / "dist"
    apk = dist / f"Omnira-{tag}-android-arm64.apk"
    inputs = ROOT / "packages"
    if action == "windows":
        windows(ROOT / "app/build/windows/x64/runner/Release", ROOT / win)
    elif action == "android":
        dist.mkdir()
        sign_apk(inputs / "app-release.apk", apk)
    elif action == "sign":
        key = os.environ.pop("RELEASE_ED25519_PRIVATE_KEY").encode("ascii")
        if not key:
            raise ValueError("Missing RELEASE_ED25519_PRIVATE_KEY")
        packages = [apk]
        for path in [inputs / win, *cli_archives(inputs)]:
            packages.append(Path(shutil.copyfile(path, dist / path.name)))
        sign_assets(dist, packages, key, ROOT / "release-signing.pub")


if __name__ == "__main__":
    main()
