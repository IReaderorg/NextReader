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


if __name__ == "__main__":
    unittest.main()
