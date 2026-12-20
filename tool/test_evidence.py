"""Repository-level verification evidence using disposable local Git trees."""
from dataclasses import replace
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from verification import VerificationError
from verification.cli import parse, report_for
from verification.evidence import capture
from verification.plan import Step


class Inputs(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.git("init", "--quiet")
        self.git("config", "user.name", "Synthetic")
        self.git("config", "user.email", "test@example.invalid")
        self.source = self.root / "source.rs"
        self.source.write_bytes(b"one")
        (self.root / ".gitignore").write_bytes(b".local/\n")
        self.git("add", "--", "source.rs", ".gitignore")
        self.git("commit", "-qm", "seed")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.root, check=True,
                              capture_output=True).stdout.strip()

    def test_exact_input_head_dirty_untracked_renamed_and_removed(self):
        first = capture(self.root)
        self.assertTrue(first.clean)
        self.assertEqual(first.revision.encode(), self.git("rev-parse", "HEAD"))
        self.assertEqual(first, capture(self.root))
        self.source.write_bytes(b"two")
        second = capture(self.root)
        self.assertFalse(second.clean)
        self.assertNotEqual(first.input_digest, second.input_digest)
        self.source.write_bytes(b"six")
        third = capture(self.root)
        self.assertNotEqual(third.input_digest, second.input_digest)
        self.git("add", "--", "source.rs")
        self.source.write_bytes(b"one")
        self.assertNotEqual(first, capture(self.root))
        private = self.root / "user-secret"
        private.write_bytes(b"private-content")
        before_rename = capture(self.root)
        private = private.rename(self.root / "test")
        after_rename = capture(self.root)
        self.assertNotEqual(before_rename, after_rename)
        private.unlink()
        self.source.unlink()
        report = first.report(capture(self.root))
        self.assertFalse(report["unchanged"])
        wire = json.dumps(before_rename.report(after_rename))
        for text in ("user-secret", "private-content", str(self.root)):
            self.assertNotIn(text, wire)

    def test_flags_tools_and_device_specific_step_identity(self):
        initial = capture(self.root)
        with patch.dict(os.environ, RUSTFLAGS="--cfg private_marker"):
            newer = capture(self.root)
        self.assertNotEqual(initial.environment_digest, newer.environment_digest)
        self.assertNotIn("private_marker", json.dumps(initial.report(newer)))
        self.assertFalse(initial.report(newer)["unchanged"])
        self.assertFalse(initial.report(replace(initial, revision="a"*40))["unchanged"])

    def test_virtual_or_hidden_inputs_do_not_qualify_for_reuse(self):
        self.git("update-index", "--assume-unchanged", "source.rs")
        with self.assertRaises(VerificationError):
            capture(self.root)

    def test_local_runtime_artifacts_do_not_invalidate_inputs(self):
        before = capture(self.root)
        private = self.root / ".local"
        private.mkdir()
        (private / "diagnostics.log").write_bytes(b"unstable")
        self.assertEqual(before, capture(self.root))

    def test_cross_revision_edits_turn_a_green_command_into_stale_evidence(self):
        def run(steps, root, **kwargs):
            self.source.write_bytes(b"concurrent edit")
            return [{"id": s.key, "status": "passed", "elapsedMs": 1} for s in steps]
        with patch("verification.cli.execute", side_effect=run):
            report = report_for(self.root, parse(["test", "--flutter", "--json"]))
        self.assertEqual(report["status"], "failed")
        self.assertFalse(report["evidence"]["unchanged"])
        self.assertEqual(report["plans"][0]["results"][0]["status"], "passed")
        self.assertNotIn("concurrent edit", json.dumps(report))

    def test_report_for_nested_root_does_not_inherit_the_wrong_checkout(self):
        other = self.root / "another"
        other.mkdir()
        with self.assertRaises(VerificationError):
            capture(other)

    def test_recipe_fingerprint_binds_flags_and_prerequisites(self):
        from verification.evidence import recipe
        step = Step("rust.test", ("cargo", "test"), "engine")
        stamp = recipe((step,))
        for other in (replace(step, argv=step.argv + ("--locked",)),
                      replace(step, requires=("rust.fixture",)), replace(step, cwd="app")):
            self.assertNotEqual(stamp, recipe((other,)))

    def test_only_real_matching_focused_steps_may_be_reused_once(self):
        from verification import ledger
        tool = self.root / "tool"
        (tool / "l10n").mkdir(parents=True)
        # Execute a full portable tooling plan in an isolated synthetic checkout.
        for script in ("architecture.py", "architecture_test.py", "l10n/import_catalog.py",
                       "test_example.py", "l10n/test_import.py"):
            (tool / script).write_bytes(
                b"from pathlib import Path\nimport unittest\nassert Path('source.rs').is_file()\n"
                b"class Fixture(unittest.TestCase):\n"
                b"    def test_file(self):\n        self.assertTrue(Path('source.rs').is_file())\n"
            )
        # Match the checked-in contract command and fail if its freshness
        # requirement ever disappears from the portable verification lane.
        (tool / "contracts.py").write_bytes(
            b"import sys\nassert sys.argv[1:] == ['verify', '--require-stamp']\n"
        )
        self.git("add", "--", "tool")
        self.git("commit", "-qm", "add tooling")
        args = parse(["verify", "--feature", "tooling", "--jobs", "2", "--reuse", "--json"])

        def verify():
            report = report_for(self.root, args)
            self.assertEqual(report["status"], "passed", report["plans"][0]["results"])
            audit = [row for row in report["plans"][0]["results"] if row["id"] == "contracts.audit"]
            self.assertEqual(len(audit), 1)
            self.assertFalse(audit[0].get("reused"))
            self.assertIsNotNone(ledger.save(self.root, report))
            return {row["id"] for row in report["plans"][0]["results"] if row.get("reused")}

        self.assertFalse(verify())
        self.assertEqual(verify(), {"tooling.architecture", "architecture", "l10n.test", "l10n.check"})
        self.assertFalse(verify())
        self.source.write_bytes(b"changed")
        self.assertFalse(verify())


if __name__ == "__main__":
    unittest.main()
