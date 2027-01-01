"""Check both development entry points from a different working directory."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

TOOL = Path(__file__).resolve().parent
SHELL = shutil.which("pwsh") or shutil.which("powershell.exe")


class DevEntryPoints(unittest.TestCase):
    def invoke(self, argv, expected=0):
        with tempfile.TemporaryDirectory() as work:
            proc = subprocess.run(argv, capture_output=True, cwd=work, timeout=30)
        self.assertEqual(proc.returncode, expected, proc.stderr.decode(errors="replace")[:200])
        self.assertNotIn(b"secret-marker", proc.stdout + proc.stderr)
        return json.loads(proc.stdout)

    def portable(self, *args, expected=0):
        return self.invoke(
            [sys.executable, "-B", str(TOOL / "dev.py"), *args, "--dry-run", "--json"],
            expected,
        )

    def ps(self, *args, expected=0):
        return self.invoke(
            [SHELL, "-NoProfile", "-NonInteractive", "-File", str(TOOL / "dev.ps1"),
             *args, "-DryRun", "-Json"], expected
        )

    def test_denies_unknown_scope_without_echoing_arguments(self):
        result = self.portable("verify", "--feature", "secret-marker", expected=2)
        self.assertEqual(result["status"], "error")

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_local_community_defaults_apply_to_reader_builds_and_exclude_probes(self):
        # Never pass a real configuration to the SDK or interact with a device.
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for name in ("app", "tool", ".local"):
                (root / name).mkdir()
            for script in ("dev.ps1", "install-android.ps1"):
                shutil.copyfile(TOOL / script, root / "tool" / script)
            (root / "app/pubspec.lock").write_text("packages: {}\n", encoding="utf-8")
            (root / ".local/ireader-community.json").write_text('{"sample":"secret-marker"}')
            external = root / "external-defines.json"
            external.write_text('{"sample":"secret-marker"}', encoding="utf-8")
            probe = r"""
                $ErrorActionPreference = 'Stop'
                $global:LASTEXITCODE = 0
                function flutter { if ($args[0] -in @('run','build')) { $args -join ' ' } }
                function adb { throw 'Unexpected device access' }
                & ./tool/dev.ps1 preview
                & ./tool/dev.ps1 preview -NoCommunityDefaults
                & ./tool/dev.ps1 apk -Release -CommunityDefaults
                & ./tool/dev.ps1 apk -Release -DefinesFile external-defines.json
                & ./tool/dev.ps1 apk -Release -SplitPerAbi -NoCommunityDefaults
                foreach ($abi in 'arm64-v8a','armeabi-v7a','x86_64') {
                    & ./tool/dev.ps1 apk -Release -SplitPerAbi -ApkAbi $abi -NoCommunityDefaults
                }
                try { & ./tool/dev.ps1 apk -ApkAbi x86_64; exit 8 }
                catch { if ($_.Exception.Message -notlike '-ApkAbi requires*') { throw } }
                try { & ./tool/dev.ps1 preview -SplitPerAbi; exit 9 }
                catch { if ($_.Exception.Message -notlike '-SplitPerAbi requires*') { throw } }
                try { & ./tool/dev.ps1 native -CommunityDefaults; exit 10 }
                catch { if ($_.Exception.Message -notlike 'Community defaults are*') { throw } }
                try { & ./tool/dev.ps1 native -DefinesFile external-defines.json; exit 11 }
                catch { if ($_.Exception.Message -notlike 'Defines files are*') { throw } }
                try {
                    & ./tool/install-android.ps1 -Device synthetic -ProbeId ('a' * 32) -CommunityDefaults
                    exit 12
                } catch { if ($_.Exception.Message -notlike 'Android verification probes*') { throw } }
                Write-Output 'Refused community defaults for verification probes.'
            """
            result = subprocess.run([SHELL, "-NoProfile", "-NonInteractive", "-Command", probe],
                                    cwd=root, capture_output=True, timeout=30)
            self.assertNotIn(b"secret-marker", result.stdout + result.stderr)
            self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace")[:200])
            self.assertEqual(result.stdout.decode().splitlines(), [
                "run --no-pub -d chrome --dart-define-from-file=../.local/ireader-community.json",
                "run --no-pub -d chrome",
                "build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=build/app/outputs/symbols/android-release --dart-define-from-file=../.local/ireader-community.json",
                f"build apk --release --target-platform android-arm64 --obfuscate --split-debug-info=build/app/outputs/symbols/android-release --dart-define-from-file={external.resolve()}",
                "build apk --release --split-per-abi --target-platform android-arm,android-arm64,android-x64 --obfuscate --split-debug-info=build/app/outputs/symbols/android-release",
                *(f"build apk --release --split-per-abi --target-platform {platform} --obfuscate --split-debug-info=build/app/outputs/symbols/android-release"
                  for platform in ("android-arm64", "android-arm", "android-x64")),
                "Refused community defaults for verification probes.",
            ])

    def test_portable_rust_selection_does_not_invoke_flutter(self):
        report = self.portable("test", "--rust")
        self.assertEqual(report["schemaVersion"], 1)
        ids = {step["id"] for step in report["plans"][0]["checks"]}
        self.assertIn("rust.test", ids)
        self.assertNotIn("flutter.test", ids)

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_powershell_and_portable_plans_match(self):
        self.assertEqual(self.ps("playground", "-Story", "reader"),
                         self.portable("playground", "--story", "reader"))
        self.assertEqual(self.ps("playground", "-Device", "secret-marker", expected=2),
                         self.portable("playground", "--device", "secret-marker", expected=2))
        self.assertEqual(
            self.ps("verify", "-Reuse", "-Feature", "tooling"),
            self.portable("verify", "--reuse", "--feature", "tooling"),
        )
        self.assertEqual(
            self.ps("test", "-Jobs", "1", "-Feature", "diagnostics"),
            self.portable("test", "--jobs", "1", "--feature", "diagnostics"),
        )
        self.assertEqual(
            self.ps("verify", "-Feature", "downloads", "-CompareFull"),
            self.portable("verify", "--feature", "downloads", "--compare-full"),
        )
        self.assertEqual(
            self.ps("verify", "-Changed", "-Base", "HEAD", "-Level", "fast"),
            self.portable("verify", "--changed", "--base", "HEAD", "--level", "fast"),
        )

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_powershell_preserves_failure_status(self):
        self.assertEqual(
            self.ps("verify", "-Feature", "secret-marker", expected=2)["status"], "error"
        )

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_queue_wrapper_has_no_implicit_trust_or_unreviewed_arguments(self):
        self.assertEqual(
            self.ps("queue", "-Plan", "-Manifest", "../secret-marker.json", expected=2),
            self.portable("queue", "plan", "--manifest", "../secret-marker.json", expected=2),
        )
        for args in (["-Plan", "-Status"], ["-Check", "-Full"], ["-Check", "-Device", "secret-marker"],
                     ["-Plan", "-TrustCode"], ["-Status", "-TrustCode"], ["-TrustCode"]):
            report = self.ps("queue", "-Manifest", ".local/test.json", *args, expected=2)
            self.assertEqual(report["code"], "arguments")

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_workspace_entry_points_match_and_reject_unused_arguments(self):
        self.assertEqual(
            self.ps("workspace", "-Create", "-Name", "test-dev-wrapper", "-Feature",
                    "downloads", "-Scope", "engine/tests/wrapper_demo.rs"),
            self.portable("workspace", "create", "--name", "test-dev-wrapper", "--feature",
                          "downloads", "--scope", "engine/tests/wrapper_demo.rs"),
        )
        self.assertEqual(self.ps("workspace", "-Status"), self.portable("workspace", "status"))
        for args in (["-Status", "-Create"], ["-Status", "-Invalidate"],
                     ["-Verify", "-Device", "secret-marker"], ["-Status", "-Full"]):
            report = self.ps("workspace", *args, expected=2)
            self.assertEqual(report["status"], "error")

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_serve_watch_and_allow_origin_options(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for name in ("app", "engine", "tool"):
                (root / name).mkdir()
            shutil.copyfile(TOOL / "dev.ps1", root / "tool" / "dev.ps1")
            (root / "app/pubspec.lock").write_text("packages: {}\n", encoding="utf-8")
            probe = r"""
                $ErrorActionPreference = 'Stop'
                $global:LASTEXITCODE = 0
                function flutter { throw "Unexpected flutter invocation: $($args -join ' ')" }
                function python { throw "Unexpected python invocation: $($args -join ' ')" }
                function cargo { Write-Output "CARGO: $($args -join ' ')" }
                function watchexec { Write-Output "WATCH: $($args -join ' ')" }
                & ./tool/dev.ps1 serve -Watch -Bind 127.0.0.1:8787 -AllowOrigin http://localhost:8080 -DataDir demo-data
                try { & ./tool/dev.ps1 preview -Watch; exit 8 }
                catch { if ($_.Exception.Message -notlike '-Watch requires*') { throw } }
                try { & ./tool/dev.ps1 serve -Watch -Release; exit 9 }
                catch { if ($_.Exception.Message -notlike '-Watch requires*') { throw } }
                try { & ./tool/dev.ps1 serve -Watch -Lan; exit 10 }
                catch { if ($_.Exception.Message -notlike '-Watch requires*') { throw } }
                try { & ./tool/dev.ps1 serve -Watch -SkipWebBuild; exit 11 }
                catch { if ($_.Exception.Message -notlike '-Watch requires*') { throw } }
                try { & ./tool/dev.ps1 serve -Lan -AllowOrigin http://localhost:8080; exit 12 }
                catch { if ($_.Exception.Message -notlike '-AllowOrigin requires*') { throw } }
                try { & ./tool/dev.ps1 preview -AllowOrigin http://localhost:8080; exit 13 }
                catch { if ($_.Exception.Message -notlike '-AllowOrigin requires*') { throw } }
                Remove-Item Function:\watchexec
                $env:PATH = ''
                try { & ./tool/dev.ps1 serve -Watch; exit 14 }
                catch { if ($_.Exception.Message -notlike 'watchexec is required*') { throw } }
                Write-Output 'Validated serve -Watch and -AllowOrigin.'
            """
            result = subprocess.run([SHELL, "-NoProfile", "-NonInteractive", "-Command", probe],
                                    cwd=root, capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace")[:400])
            lines = result.stdout.decode().splitlines()
            expected_engine = str(root.resolve() / "engine")
            expected_manifest = str(root.resolve() / "engine" / "Cargo.toml")
            self.assertEqual(lines, [
                f"WATCH: -r -w {expected_engine} -e rs,toml -- cargo run --locked --manifest-path {expected_manifest} -p omnira_server -- --headless --bind 127.0.0.1:8787 --allow-origin http://localhost:8080 --data-dir demo-data",
                "Validated serve -Watch and -AllowOrigin.",
            ])

    @unittest.skipUnless(SHELL, "requires PowerShell")
    def test_android_watch_option(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for name in ("app", "engine", "tool"):
                (root / name).mkdir()
            shutil.copyfile(TOOL / "dev.ps1", root / "tool" / "dev.ps1")
            (root / "app/pubspec.lock").write_text("packages: {}\n", encoding="utf-8")
            probe = r"""
                $ErrorActionPreference = 'Stop'
                $global:LASTEXITCODE = 0
                function flutter { throw "Unexpected flutter invocation: $($args -join ' ')" }
                function adb { throw "Unexpected adb invocation: $($args -join ' ')" }
                function watchexec { Write-Output "WATCH: $($args -join ' ')" }
                & ./tool/dev.ps1 android -Device sample-phone -Watch
                & ./tool/dev.ps1 android -Device sample-phone -Watch -NoCommunityDefaults
                try { & ./tool/dev.ps1 android -Watch; exit 8 }
                catch { if ($_.Exception.Message -notlike '-Watch requires*') { throw } }
                Remove-Item Function:\watchexec
                $env:PATH = ''
                try { & ./tool/dev.ps1 android -Device sample-phone -Watch; exit 9 }
                catch { if ($_.Exception.Message -notlike 'watchexec is required*') { throw } }
                Write-Output 'Validated android -Watch.'
            """
            result = subprocess.run([SHELL, "-NoProfile", "-NonInteractive", "-Command", probe],
                                    cwd=root, capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace")[:400])
            lines = result.stdout.decode().splitlines()
            expected_engine = str(root.resolve() / "engine")
            expected_dev = str(root.resolve() / "tool" / "dev.ps1")
            expected_shell = "pwsh" if Path(SHELL).stem.lower() == "pwsh" else "powershell"
            base = (
                f"WATCH: -r -w {expected_engine} -e rs,toml --shell=none -- "
                f"{expected_shell} -NoProfile -ExecutionPolicy Bypass -File {expected_dev} "
                "android -Device sample-phone"
            )
            self.assertEqual(lines, [
                base,
                f"{base} -NoCommunityDefaults",
                "Validated android -Watch.",
            ])


if __name__ == "__main__":
    unittest.main()
