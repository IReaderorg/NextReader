"""Synthetic APKs only. No Android SDK, adb executable or real device."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import android_download_probe as jobs
import android_probe_host as host
import android_speech_probe as voice

RUN = "1" * 32
NEXT = "2" * 32
JOBS = "dev.nextreader.app.probe.jobs"
VOICE = "dev.nextreader.app.probe.voice"


class ProfilePredicate(unittest.TestCase):
    def test_only_the_framework_marker_is_allowed_next_to_a_fresh_test_profile(self):
        shell = shutil.which("sh")
        if not shell and (git := shutil.which("git")):
            git_shell = Path(git).resolve().parent.parent / "bin" / "sh.exe"
            if git_shell.is_file():
                shell = str(git_shell)
        if not shell:
            self.skipTest("POSIX shell unavailable")
        with tempfile.TemporaryDirectory() as root:
            files = Path(root) / "files"
            files.mkdir()
            check = host._PROFILE.format(length=1, marker="a", state="owned")

            def accepted():
                result = subprocess.run([shell, "-c", check], cwd=root,
                                        capture_output=True, timeout=10)
                return result.returncode == 0 and result.stdout.strip() == b"fresh"

            self.assertTrue(accepted())
            artifact = files / "profileInstalled"
            artifact.write_bytes(bytes(24))
            self.assertTrue(accepted())
            artifact.write_bytes(bytes(25))
            self.assertFalse(accepted())
            artifact.write_bytes(bytes(24))
            (files / "other").touch()
            self.assertFalse(accepted())
            (files / "other").unlink()
            artifact.unlink()
            artifact.mkdir()
            self.assertFalse(accepted())


class Profiles(unittest.TestCase):
    def setUp(self):
        guard = patch("subprocess.run", side_effect=AssertionError("device"))
        guard.start()
        self.addCleanup(guard.stop)
        private = tempfile.TemporaryDirectory()
        self.addCleanup(private.cleanup)
        self.root = Path(private.name)
        self.apk = self.root / "app/build/app/outputs/flutter-apk/app-debug.apk"
        self.apk.parent.mkdir(parents=True)
        self.apk.write_bytes(b"synthetic APK")
        self.package = JOBS
        self.signer = "b" * 64
        self.owner = RUN
        self.current = None
        self.profile = b"fresh"
        self.installs = []
        self.profiles = 0

    def inspect(self, *args, **kwargs):
        self.assertIn("check-android-package.ps1", args)
        return json.dumps(dict(package=self.package, versionCode=1, scope=1,
                               signer=self.signer, owner=self.owner))

    def adb(self, *args, **options):
        package = self.expected
        path = f"/data/app/~~abc==/{package}-valid==/base.apk"
        if args == ("shell", "am", "get-current-user"):
            return b"0\n"
        if args[:4] == ("shell", "pm", "list", "packages"):
            self.assertEqual(args[-1], package)
            # PackageManager returns substring matches, including startup for
            # the ordinary probe. A dedicated package must never select those.
            installed = ["dev.nextreader.app.probe", "dev.nextreader.app.probe.startup"]
            if self.current:
                installed.append(package)
            return b"".join(f"package:{item}\n".encode() for item in installed if args[-1] in item)
        if args == ("shell", "pm", "path", "--user", "0", package):
            return f"package:{path}\n".encode()
        if args == ("shell", "toybox", "sha256sum", path):
            return f"{self.current}  {path}\n".encode()
        if args[:4] == ("shell", "-T", "run-as", package):
            self.profiles += 1
            return self.profile
        if args[:4] == ("install", "--no-streaming", "--user", "0"):
            self.assertIn("-t", args)
            self.installs.append(args[4])
            checked = Path(args[-1])
            self.assertNotEqual(checked, self.apk)
            self.current = hashlib.sha256(checked.read_bytes()).hexdigest()
            return b"Performing Push Install\nSuccess\n"
        self.fail("unexpected action")

    def guards(self, package=JOBS):
        self.package = self.expected = package
        for guard in (patch.object(host, "ROOT", self.root),
                      patch("startup_device.script", side_effect=self.inspect)):
            guard.start()
            self.addCleanup(guard.stop)

    def test_components_and_empty_installs_do_not_select_a_sibling(self):
        self.assertEqual(jobs.ACTIVITY, JOBS + "/dev.nextreader.app.MainActivity")
        self.assertEqual(voice.COMPONENT, VOICE + "/dev.nextreader.app.speech.SpeechProbe")
        for purpose, package in (("download", JOBS), ("speech", VOICE)):
            self.guards(package)
            self.apk.write_bytes(package.encode())
            with host.scope(purpose):
                host.install(self.adb, purpose, RUN)
                host.preflight(self.adb, purpose, run=RUN)
            self.current = None
        self.assertEqual(self.installs, ["-R", "-R"])

    def test_changed_apk_or_run_is_refused_before_any_profile_access(self):
        self.guards()
        for package, run in ((JOBS, NEXT), (VOICE, RUN), ("dev.nextreader.app.probe", RUN)):
            self.package, self.owner = package, run
            with self.assertRaises(host.Refused):
                host.install(self.adb, "download", RUN)
        self.assertEqual(self.installs, [])
        self.current = "a" * 64
        with self.assertRaises(host.Refused):
            host.preflight(self.adb, "download")
        self.assertEqual(self.profiles, 0)

    def test_authorized_upgrade_rejects_unknown_signer_reused_nonce_and_active_seed(self):
        self.guards()
        host.install(self.adb, "download", RUN)
        self.apk.write_bytes(b"next candidate")
        self.profile = b"owned"
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", RUN)
        self.owner = NEXT
        self.signer = "c" * 64
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT)
        self.signer = "b" * 64
        self.profile = b"active"
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT)
        self.profile = b"owned"
        host.install(self.adb, "download", NEXT)
        self.assertEqual(self.installs, ["-R", "-r"])
        with self.assertRaises(host.Refused):
            host.preflight(self.adb, "download", run=RUN)
        self.current = "f" * 64
        with self.assertRaises(host.Refused):
            host.preflight(self.adb, "download", run=NEXT)

    def test_interrupted_finish_binds_both_installs_and_the_original_profile(self):
        self.guards()
        host.install(self.adb, "download", RUN)
        self.apk.write_bytes(b"synthetic recovery")
        self.owner = NEXT
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT, finish=RUN)
        self.profile = b"active"
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT, finish="a" * 31)
        with self.assertRaises(host.Refused):
            host.install(self.adb, "speech", NEXT, finish=RUN)
        self.signer = "c" * 64
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT, finish=RUN)
        self.signer = "b" * 64
        with self.assertRaises(host.Refused):
            host.install(self.adb, "download", NEXT, finish=NEXT)
        self.assertEqual(self.installs, ["-R"])
        host.install(self.adb, "download", NEXT, finish=RUN)
        self.assertEqual(self.installs, ["-R", "-r"])
        host.check_recovery(self.adb, NEXT, owner=RUN)
        with self.assertRaises(host.Refused):
            host.check_recovery(self.adb, NEXT, owner="../invalid")
        with self.assertRaises(host.Refused):
            host.preflight(self.adb, "download", NEXT)

    def test_second_interruption_needs_the_verified_original_receipt_and_marker(self):
        self.guards()
        host.install(self.adb, "download", RUN)
        prior = host.home() / (self.current + ".json")
        self.apk.write_bytes(b"synthetic recovery")
        self.owner = NEXT
        self.profile = b"active"
        host.install(self.adb, "download", NEXT, finish=RUN)
        def exact(*args, **kwargs):
            if "run-as" in args:
                if "cat files/.download-probe-owner" in args[-1]:
                    return b"active:" + RUN.encode()
                self.assertIn("active:" + RUN, args[-1])
            return self.adb(*args, **kwargs)
        self.assertEqual(host.interrupted_owner(exact), RUN)
        with self.assertRaises(host.Refused):
            host.interrupted_owner(exact, expected="d" * 32)
        prior.unlink()
        with self.assertRaises(host.Refused):
            host.interrupted_owner(exact)

    def test_voice_does_not_accept_a_download_profile(self):
        self.guards(VOICE)
        host.install(self.adb, "speech", RUN)
        self.profile = b"owned"
        with self.assertRaises(host.Refused):
            host.preflight(self.adb, "speech", run=RUN)

    def test_disconnect_and_interleaved_build_do_not_adopt_another_apk(self):
        self.guards()
        original = hashlib.sha256(self.apk.read_bytes()).hexdigest()

        def disconnected(*args, **kwargs):
            if args[0] == "install":
                self.apk.write_bytes(b"concurrent speech output")
                self.adb(*args, **kwargs)
                raise host.Refused()
            return self.adb(*args, **kwargs)

        with self.assertRaises(host.Refused):
            host.install(disconnected, "download", RUN)
        self.assertEqual(self.current, original)
        self.assertEqual(host.preflight(self.adb, "download", RUN)["sha256"], original)
        self.owner = NEXT

        def switched(*args, **kwargs):
            reply = self.adb(*args, **kwargs)
            if args[0] == "install":
                self.current = "f"*64
            return reply

        with self.assertRaises(host.Refused):
            host.install(switched, "download", NEXT)
        self.assertEqual(self.installs, ["-R", "-r"])

    def test_archived_data_and_an_ambiguous_installed_list_are_never_adopted(self):
        self.guards()
        entry = ("package:" + JOBS + "\n").encode()
        for archived in (True, False):
            def unexpected(*args, **kwargs):
                if args[:4] == ("shell", "pm", "list", "packages"):
                    if archived:
                        return entry if "-u" in args else b""
                    return entry + entry
                return self.adb(*args, **kwargs)
            with self.assertRaises(host.Refused):
                host.install(unexpected, "download", RUN)
        self.assertEqual(self.installs, [])
        self.assertEqual(self.profiles, 0)

    def test_only_a_stopped_authenticated_seed_can_resume_the_same_fixture(self):
        self.guards()
        host.install(self.adb, "download", RUN)
        record = host.preflight(self.adb, "download", RUN)
        self.profile = b"active"
        fixture = hashlib.sha256(b"controlled").hexdigest()

        def stopped(*args):
            if args[:4] == ("shell", "-T", "sh", "-c"):
                self.assertIn(JOBS, args[-1])
                return b"stopped\n"
            return self.adb(*args)

        with self.assertRaises(host.Refused):
            jobs.resume_seed(stopped, fixture)
        jobs.checkpoint(record, fixture, 70)
        self.assertEqual(jobs.resume_seed(stopped, fixture), (RUN, 70))
        with self.assertRaises(host.Refused):
            jobs.resume_seed(stopped, "f" * 64)
        with self.assertRaises(host.Refused):
            jobs.resume_seed(lambda *args: b"running" if args[2] == "sh" else stopped(*args), fixture)
        self.profile = b"owned"
        with self.assertRaises(host.Refused):
            jobs.resume_seed(stopped, fixture)
        self.assertEqual(self.installs, ["-R"])

    def test_installed_scope_rejects_split_paths_wrong_entries_and_duplicate_lines(self):
        self.guards()
        host.install(self.adb, "download", RUN)
        for replacement in [b"package:" + VOICE.encode(), b"package:" + JOBS.encode() + b"\nextra",
                            b"package:/data/app/" + JOBS.encode() + b"-../base.apk"]:
            def altered(*args):
                if args[:3] == ("shell", "pm", "path"):
                    return replacement
                return self.adb(*args)
            with self.assertRaises(host.Refused):
                host.preflight(altered, "download", run=RUN)
        self.assertEqual(self.installs, ["-R"])


if __name__ == "__main__":
    unittest.main()
