"""Android integration failures must never reveal the device or a test log."""
import contextlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

from verification import cli
from verification.plan import Step
from verification.run import execute


ROOT = Path(__file__).resolve().parents[1]
SHELL = shutil.which("pwsh") or shutil.which("powershell.exe")


class AndroidFailure(unittest.TestCase):
    def report(self, raw, code=1):
        err = io.StringIO()
        step = Step("native.android", ("pwsh", "tool/dev.ps1", "native", "-Device", "sensitive"))
        with patch("verification.run.reserve", return_value=contextlib.nullcontext(True)), \
                patch("verification.run.subprocess.run") as ordinary, \
                patch("verification.failures.subprocess.Popen") as popen, \
                contextlib.redirect_stderr(err):
            ordinary.return_value.returncode = code
            child = popen.return_value.__enter__.return_value
            child.stdout = io.BytesIO(raw)
            child.wait.return_value = code
            row, = execute([step], ROOT, events=cli._progress)
        self.assertEqual(row["exitCode"], code)
        self.assertNotIn("sensitive", json.dumps(row) + err.getvalue())
        self.assertNotIn("cargo", err.getvalue())
        self.progress = err.getvalue()
        return row.get("hint", "")

    def test_only_stage_and_bounded_case_numbers_are_retained(self):
        for reason in ("install", "launch", "process", "log", "timeout 0", "timeout 53", "case 12", "empty"):
            with self.subTest(reason=reason):
                raw = f"sensitive\nOmnira Android failure {reason}\r\nsensitive\n".encode()
                hint = self.report(raw)
                self.assertIn(f"Android probe {reason}.", hint)
                self.assertIn(hint, self.progress)
                self.assertIn("dev.ps1 native", hint)
                self.assertEqual(self.report(raw, 0), "")

    def test_bad_markers_do_not_supply_hints(self):
        line = b"Omnira Android failure "
        for raw in (line + b"case 12345\n", line + b"case 0\n", line + b"case 01\n",
                    line + b"case 12 sensitive\n", line + b"sensitive\n", line + b"launch",
                    b"!" * 8192 + line + b"log\n", line + b"timeout -1\n"):
            self.assertNotIn("Android probe", self.report(raw))


@unittest.skipUnless(SHELL, "Requires PowerShell")
class AndroidLauncher(unittest.TestCase):
    def test_package_inspection_without_adb(self):
        # The Windows release runner has build-tools, but no adb on PATH.
        with tempfile.TemporaryDirectory() as work:
            apk = Path(work) / "invalid.apk"
            apk.write_bytes(b"invalid")
            env = dict(os.environ, PATH=work, ANDROID_HOME="", ANDROID_SDK_ROOT="")

            def inspect():
                result = subprocess.run(
                    [SHELL, "-NoProfile", "-NonInteractive", "-File",
                     ROOT / "tool/check-android-package.ps1", "-Apk", apk, "-Arm64Release"],
                    env=env, capture_output=True, timeout=30)
                self.assertNotEqual(result.returncode, 0)
                return result.stderr

            self.assertIn(b"Android SDK build-tools", inspect())
            sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
            if sdk and any((Path(sdk) / "build-tools").glob("*/aapt*")):
                env["ANDROID_HOME"] = sdk
                self.assertIn(b"Cannot read APK identity", inspect())

            for conflict in (["-DebugBuild", "-Arm64Release"], ["-DebugBuild", "-Probe"]):
                result = subprocess.run(
                    [SHELL, "-NoProfile", "-NonInteractive", "-File",
                     ROOT / "tool/check-android-package.ps1", "-Apk", apk, *conflict],
                    env=env, capture_output=True, timeout=30)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(b"Select only one valid probe identity", result.stderr)

    def test_only_the_shell_launched_synthetic_activity_can_light_the_display(self):
        source = ROOT / "app" / "android" / "app" / "src"
        android = "{http://schemas.android.com/apk/res/android}"
        tools = "{http://schemas.android.com/tools}"
        opted_in = []
        for manifest in source.glob("*/AndroidManifest.xml"):
            app = ElementTree.parse(manifest).find("application")
            if app is None:
                continue
            for activity in app.findall("activity"):
                flags = [activity.get(android + key) for key in ("showWhenLocked", "turnScreenOn")]
                if not any(flags):
                    continue
                opted_in.append(manifest.parent.name)
                self.assertEqual(flags, ["true", "true"])
                self.assertEqual(app.get(android + "testOnly"), "true")
                self.assertEqual(app.get(android + "allowBackup"), "false")
                self.assertEqual(activity.get(android + "permission"), "android.permission.DUMP")
                self.assertEqual(activity.find("intent-filter").get(tools + "node"), "removeAll")
        self.assertEqual(opted_in, ["integrationProbe"])

    def test_native_cases_are_visible_to_the_integration_binding(self):
        # The probe reports IntegrationTestWidgetsFlutterBinding.results.
        # Plain test() can fail without contributing to that result.
        folder = ROOT / "app" / "integration_test"
        missing = [
            f"{path.name}:{number}"
            for path in sorted(folder.glob("*.dart"))
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1)
            if re.match(r"^\s*test\s*\(", line)
        ]
        self.assertEqual(missing, [], "Use testWidgets for device integration cases")

    def test_synthetic_launcher_uses_only_the_current_run_and_keeps_raw_logs_private(self):
        # Exercise the actual launcher without an SDK, a phone or a real clock delay.
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            (root / "app").mkdir()
            (root / "tool").mkdir()
            script = (ROOT / "tool/android-probe.ps1").read_text(encoding="utf-8")
            (root / "tool/android-probe.ps1").write_text(
                script.replace("AddMinutes(2)", "AddMinutes(0)"), encoding="utf-8")
            (root / "tool/install-android.ps1").write_text(
                "param($Device,$ProbeId)\n$global:ticket=$ProbeId\n", encoding="utf-8")
            fake = r"""
function Start-Sleep { param($Seconds) }
function adb {
    $global:LASTEXITCODE = 0
    if ($args -contains 'start') { return 'Status: timeout' }
    if ($args -contains 'force-stop') {
        if ($args[-1] -cne 'dev.omnira.app.probe') { throw 'Wrong cleanup target' }
        $global:stopped++
        return
    }
    if ($args -contains 'pidof') {
        if ($global:reported -and $mode -eq 'exited') {
            if ($args[-1] -like '*echo stopped*') { return 'stopped' }
            $global:LASTEXITCODE = 1
            return
        }
        if ($global:reported -and $mode -eq 'lost') { $global:LASTEXITCODE = 1; return }
        if ($global:reported -and $mode -eq 'multiple') { return '123','456' }
        return '123'
    }
    if ($args -notcontains 'logcat') { throw 'Unexpected command' }
    'sensitive'
    'Omnira probe old passed (99 cases)'
    "Omnira probe $global:ticket passed (1 cases) sensitive"
    "Omnira progress $global:ticket 4"
    if ($mode -in 'passed','lost','multiple','exited') {
        $global:reported = $true
        "Omnira probe $global:ticket passed (5 cases)"
    }
    if ($mode -eq 'case') { "Omnira probe $global:ticket failed (5 cases) at 3" }
    if ($mode -eq 'empty') { "Omnira probe $global:ticket failed (0 cases) at 0" }
}
$global:stopped=0
foreach ($mode in 'passed','case','empty','timeout','lost','multiple','exited') {
    $global:reported = $false
    try { & ./tool/android-probe.ps1 -Device synthetic; "success $mode" }
    catch { "failure $mode" }
}
"stopped $global:stopped"
"""
            (root / "host.ps1").write_text(fake, encoding="utf-8")
            output = subprocess.run([SHELL, "-NoProfile", "-NonInteractive", "-File", "host.ps1"],
                                    cwd=root, capture_output=True, timeout=30, check=True)
            self.assertNotIn(b"sensitive", output.stdout + output.stderr)
            self.assertIn(b"stopped 4", output.stdout)
            self.assertIn(b"success passed", output.stdout)
            self.assertNotIn(b"success case", output.stdout)
            self.assertIn(b"failure lost", output.stdout)
            self.assertIn(b"failure multiple", output.stdout)
            self.assertIn(b"success exited", output.stdout)
            self.assertEqual(output.stdout.count(b"Omnira probe passed"), 2)
            for reason in (b"case 3", b"empty", b"timeout 4"):
                self.assertIn(b"Omnira Android failure " + reason, output.stdout)

    def test_render_disconnect_requires_proof_before_cleanup_and_success(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            shutil.copyfile(ROOT / "tool/render-probe.ps1", root / "render-probe.ps1")
            (root / "install-android.ps1").write_text(
                "param($ProbeId)\n$global:ticket=$ProbeId\n", encoding="utf-8")
            fake = r"""
function Start-Sleep { param($Seconds) }
function python {
    if ($global:phase -ne 'exited') { throw 'Unexpected report' }
    $global:LASTEXITCODE = 0
    'reported after exit'
}
function adb {
    $global:LASTEXITCODE = 0
    if ($args -contains 'get-state') { return 'device' }
    if ($args -contains 'start') { return }
    if ($args -contains 'force-stop') { $global:stopped++; return }
    if ($args -contains 'pidof') {
        if ($global:reported) {
            if ($global:phase -eq 'exited' -and $args[-1] -like '*echo stopped*') { return 'stopped' }
            $global:LASTEXITCODE = 1
            return
        }
        return '123'
    }
    if ($args -notcontains 'logcat') { throw 'Unexpected command' }
    if ($global:phase -eq 'before') { $global:LASTEXITCODE = 1; return }
    $global:reported = $true
    "Omnira render $global:ticket " + '{"seq":0,"kind":"start","workload":{}}'
    "Omnira render $global:ticket " + '{"seq":1,"kind":"complete"}'
}
$global:stopped=0
foreach ($global:phase in 'before','after','exited') {
    $global:reported = $false
    & ./render-probe.ps1 -Device synthetic -Lab 1
    "result $LASTEXITCODE"
}
"stopped $global:stopped"
"""
            (root / "host.ps1").write_text(fake, encoding="utf-8")
            output = subprocess.run([SHELL, "-NoProfile", "-NonInteractive", "-File", "host.ps1"],
                                    cwd=root, capture_output=True, timeout=30, check=True)
            self.assertIn(b"probe_interrupted", output.stdout)
            self.assertIn(b"probe_cleanup_failed", output.stdout)
            self.assertEqual(output.stdout.count(b"result 2"), 2)
            self.assertIn(b"reported after exit", output.stdout)
            self.assertEqual(output.stdout.count(b"result 0"), 1)
            self.assertIn(b"stopped 0", output.stdout)
