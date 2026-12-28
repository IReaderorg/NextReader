"""Exercise the release gate with disposable artifacts and signing keys."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import release


class Release(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_manual_release_from_main_creates_or_reuses_only_the_requested_tag(self):
        manifest = "version: 1.0.0+2"
        tag = "v1.0.0-rc.1"
        self.assertEqual(release.release_tag("refs/heads/main", tag, manifest), tag)
        self.assertEqual(release.release_tag(f"refs/tags/{tag}", tag, manifest), tag)
        self.assertEqual(release.release_tag(f"refs/tags/{tag}", "", manifest), tag)
        for ref, requested in (("refs/heads/main", ""), ("refs/heads/dev", tag),
                               ("refs/heads/main", "v1.1.0"), ("refs/heads/main", "../tag"),
                               (f"refs/tags/{tag}", "v1.0.0")):
            with self.assertRaises(ValueError):
                release.release_tag(ref, requested, manifest)

    def test_tag_must_match_app_version(self):
        for tag in ("v1.2.3", "v1.2.3-rc.1"):
            release.check_tag(tag, "version: 1.2.3+5")
        for tag in ("v1.2.4", "v1.2.3/foo", "main", "v1.2.3; echo"):
            with self.assertRaises(ValueError):
                release.check_tag(tag, "version: 1.2.3+5")

    def test_windows_archive_includes_runtime_and_excludes_build_files(self):
        for path in ("omnira.exe", "omnira_engine.dll", "flutter_windows.dll", "data/app.so",
                     "THIRD_PARTY_NOTICES.txt", "lib.lib", "app.pdb", "private.jks"):
            target = self.root / path
            target.parent.mkdir(exist_ok=True)
            target.write_bytes(b"test")
        archive = self.root / "app.zip"
        release.windows(self.root, archive)
        with ZipFile(archive) as bundle:
            self.assertEqual(set(bundle.namelist()), {
                "omnira.exe", "omnira_engine.dll", "flutter_windows.dll", "data/app.so",
                "THIRD_PARTY_NOTICES.txt", "LICENSE", "NOTICE.md"})
        (self.root / "data/app.so").unlink()
        with self.assertRaises(ValueError):
            release.windows(self.root, self.root / "broken.zip")

    def test_android_requires_all_credentials_before_invoking_build_tools(self):
        with patch.dict("os.environ", {}, clear=True):
            with self.assertRaisesRegex(ValueError, "ANDROID_KEYSTORE_BASE64"):
                release.sign_apk(self.root / "unsigned.apk", self.root / "signed.apk")
        self.assertFalse((self.root / "signed.apk").exists())

    def test_cli_archives_require_three_different_hosts_and_matching_digests(self):
        for target in ("x86_64-pc-windows-msvc", "x86_64-unknown-linux-gnu", "aarch64-apple-darwin"):
            archive = self.root / f"omnira-cli-0.1.0-{target}.zip"
            archive.write_bytes(b"test")
            archive.with_suffix(".zip.sha256").write_text(hashlib.sha256(b"test").hexdigest())
        self.assertEqual(len(release.cli_archives(self.root)), 3)
        archive.write_bytes(b"changed")
        with self.assertRaises(ValueError):
            release.cli_archives(self.root)
        archive.unlink()
        with self.assertRaises(ValueError):
            release.cli_archives(self.root)

    @unittest.skipUnless(shutil.which("openssl"), "OpenSSL required")
    def test_detached_signatures_require_the_pinned_key(self):
        key = subprocess.check_output(["openssl", "genpkey", "-algorithm", "ED25519"])
        public = self.root / "test.pub"
        subprocess.run(["openssl", "pkey", "-pubout", "-out", public], input=key, check=True)
        package = self.root / "reader.zip"
        package.write_bytes(b"test")
        release.sign_assets(self.root, [package], key, public)
        self.assertEqual((self.root / "reader.zip.sig").stat().st_size, 64)
        self.assertEqual((self.root / "SHA256SUMS.sig").stat().st_size, 64)
        self.assertEqual((self.root / "SHA256SUMS").read_text(),
                         hashlib.sha256(b"test").hexdigest() + "  reader.zip\n")
        with self.assertRaises(subprocess.CalledProcessError):
            release.sign_assets(self.root, [package], key, release.ROOT / "release-signing.pub")
