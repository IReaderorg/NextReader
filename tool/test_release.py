"""Exercise the release gate with disposable artifacts and signing keys."""
import base64
import hashlib
import json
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
                release.sign_android_release(self.root, self.root / "dist", "v1.0.0")
        self.assertFalse((self.root / "dist").exists())

    def test_android_release_signs_all_three_abis_and_rejects_missing_abi(self):
        inputs = self.root / "packages"
        dist = self.root / "dist"
        inputs.mkdir()
        for abi, _ in release.ANDROID_RELEASE_ABIS:
            (inputs / f"app-{abi}-release.apk").write_bytes(b"apk")
        (self.root / "build-tools/36.0.0").mkdir(parents=True)
        env = {
            "ANDROID_HOME": str(self.root),
            "ANDROID_KEYSTORE_BASE64": base64.b64encode(b"disposable").decode(),
            "ANDROID_KEYSTORE_PASSWORD": "test-store",
            "ANDROID_KEY_PASSWORD": "test-key",
            "ANDROID_KEY_ALIAS": "test",
        }
        signed, stores, verified, aligned = [], [], [], []

        def run(command, *, check, env):
            self.assertTrue(check)
            self.assertNotIn("ANDROID_KEYSTORE_BASE64", env)
            for password in ("ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_PASSWORD"):
                self.assertEqual(password in env, command[1] == "sign")
            if command[1] == "sign":
                store = command[command.index("--ks") + 1]
                self.assertEqual(store.read_bytes(), b"disposable")
                stores.append(store)
                output, source = command[-2:]
                signed.append((source.name, output.name))
                output.write_bytes(b"signed")
            elif command[1] == "verify":
                verified.append(command[-1])
            elif command[1] == "-c":
                aligned.append(command[-1])
            else:
                self.fail("Unexpected build tool invocation")

        with patch.dict("os.environ", env, clear=True), patch.object(release.subprocess, "run", run):
            outputs = release.sign_android_release(inputs, dist, "v1.0.0-rc.3")
        self.assertEqual(len(set(stores)), 1)
        self.assertFalse(stores[0].exists())
        self.assertEqual(verified, outputs)
        self.assertEqual(aligned, outputs)
        self.assertEqual(signed, [
            ("app-arm64-v8a-release.apk", "Omnira-v1.0.0-rc.3-android-arm64.apk"),
            ("app-armeabi-v7a-release.apk", "Omnira-v1.0.0-rc.3-android-armeabi-v7a.apk"),
            ("app-x86_64-release.apk", "Omnira-v1.0.0-rc.3-android-x86_64.apk"),
        ])
        self.assertEqual([p.name for p in outputs], [
            "Omnira-v1.0.0-rc.3-android-arm64.apk",
            "Omnira-v1.0.0-rc.3-android-armeabi-v7a.apk",
            "Omnira-v1.0.0-rc.3-android-x86_64.apk",
        ])
        (inputs / "app-x86_64-release.apk").unlink()
        with patch.dict("os.environ", env, clear=True), patch.object(release.subprocess, "run") as invoke:
            with self.assertRaisesRegex(ValueError, "x86_64"):
                release.sign_android_release(inputs, dist, "v1.0.0-rc.3")
            invoke.assert_not_called()

    def test_only_macos_is_optional_and_every_archive_needs_a_matching_digest(self):
        for target in ("x86_64-pc-windows-msvc", "x86_64-unknown-linux-gnu", "aarch64-apple-darwin"):
            archive = self.root / f"omnira-cli-0.1.0-{target}.zip"
            archive.write_bytes(b"test")
            archive.with_suffix(".zip.sha256").write_text(hashlib.sha256(b"test").hexdigest())
        self.assertEqual(len(release.cli_archives(self.root)), 3)
        archive.write_bytes(b"changed")
        with self.assertRaises(ValueError):
            release.cli_archives(self.root)
        archive.unlink()
        self.assertEqual(len(release.cli_archives(self.root)), 2)
        for target in ("x86_64-unknown-linux-gnu", "x86_64-unknown-freebsd"):
            extra = self.root / f"omnira-cli-0.2.0-{target}.zip"
            extra.write_bytes(b"test")
            extra.with_suffix(".zip.sha256").write_text(hashlib.sha256(b"test").hexdigest())
            with self.assertRaises(ValueError):
                release.cli_archives(self.root)
            extra.unlink()
        next(self.root.glob("*-pc-windows-msvc.zip")).unlink()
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

    def _valid_supabase_env(self):
        env = {"COMMUNITY_PROXY_URL": "https://proxy.example.test"}
        for index, role in enumerate(release.SUPABASE_ROLES, start=1):
            env[f"SUPABASE_{role}_URL"] = f"https://project-{index}.supabase.co"
            env[f"SUPABASE_{role}_KEY"] = f"anon-public-key-{index}"
        return env

    def test_release_defines_writes_all_public_supabase_secrets_outside_repo(self):
        env = self._valid_supabase_env()
        out = self.root / "omnira-defines.json"
        written = release.write_defines(out, env=env)
        self.assertEqual(written, out.resolve())
        payload = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(payload, env)
        with self.assertRaisesRegex(ValueError, "outside the repository"):
            release.write_defines(release.ROOT / ".local/leak.json", env=env)

    def test_release_defines_rejects_missing_non_https_or_private_keys(self):
        base = self._valid_supabase_env()
        missing = dict(base)
        missing.pop("SUPABASE_AUTH_URL")
        with self.assertRaisesRegex(ValueError, "SUPABASE_AUTH_URL"):
            release.write_defines(self.root / "missing.json", env=missing)

        http_url = dict(base, SUPABASE_AUTH_URL="http://insecure.example.test")
        with self.assertRaisesRegex(ValueError, "HTTPS"):
            release.write_defines(self.root / "http.json", env=http_url)

        secret_key = dict(base, SUPABASE_AUTH_KEY="sb_secret_super_private")
        with self.assertRaises(ValueError) as err:
            release.write_defines(self.root / "secret.json", env=secret_key)
        self.assertNotIn("super_private", str(err.exception))

        service_jwt_payload = base64.urlsafe_b64encode(
            json.dumps({"role": "service_role"}).encode("utf-8")
        ).decode("ascii").rstrip("=")
        jwt_env = dict(base, SUPABASE_AUTH_KEY=f"eyJhbGciOiJIUzI1NiJ9.{service_jwt_payload}.sig")
        with self.assertRaisesRegex(ValueError, "public anon key"):
            release.write_defines(self.root / "jwt.json", env=jwt_env)
