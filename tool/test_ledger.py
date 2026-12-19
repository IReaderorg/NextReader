"""Only closed, durable, technical verification records can be reused."""
from dataclasses import replace
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from verification.cli import parse, report_for
from verification.evidence import InputSnapshot
from verification.ledger import read, save, reusable
from verification.plan import Step
from verification.run import execute

SCOPE = InputSnapshot("a"*40, "b"*64, "c"*64, True)


def sample():
    return {
        "command": "verify", "schemaVersion": 1, "status": "passed",
        "hint": "secret", "evidence": SCOPE.report(SCOPE),
        "plans": [{"level": "feature", "elapsedMs": 15, "recipeDigest": "d"*64,
                   "capacity": {"requested": None, "jobs": 2, "threads": 8,
                                "availableMemoryMiB": 9123, "freeDiskMiB": 10300},
                   "checks": [{"argv": ["private-device"]}], "features": ["secret"],
                   "results": [{"id": name, "status": "passed", "exitCode": 0,
                                "elapsedMs": 7, "waitMs": 1, "startedMs": 1, "hint": "private"}
                               for name in ("rust.test", "l10n.check")]}],
    }


class Ledger(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.folder = self.root / ".local/verification/evidence"

    def test_exact_focused_reuse_cannot_skip_a_runtime_or_platform_gate(self):
        run_id = save(self.root, sample())
        self.assertEqual(len(run_id), 32)
        receipt, = read(self.root)
        self.assertEqual(receipt["runId"], run_id)
        for word in ("secret", "private", "argv", "hint", str(self.root)):
            self.assertNotIn(word, json.dumps(receipt))
        key = ("verify", "feature", "d"*64)
        self.assertEqual(reusable(self.root, SCOPE, *key), {"l10n.check"})
        for other in (replace(SCOPE, revision="b"*40), replace(SCOPE, clean=False),
                      replace(SCOPE, input_digest="d"*64), replace(SCOPE, environment_digest="e"*64)):
            self.assertFalse(reusable(self.root, other, *key))
        for args in (("test", "feature", "d"*64), ("verify", "feature", "c"*64),
                     ("verify", "milestone", "d"*64), ("verify", "release", "d"*64)):
            self.assertFalse(reusable(self.root, SCOPE, *args))

    def test_contention_invalid_content_and_foreign_paths_do_not_replace_results(self):
        from owned_files import lease
        self.assertEqual(read(self.root), [])
        self.assertFalse(self.folder.exists())
        run_id = save(self.root, sample())
        file = self.folder / (run_id + ".json")
        payload = json.loads(file.read_text())
        for malformed in ({"owner": "secret"}, {**payload, "private": "credential"},
                          {**payload, "plans": [None]}, {**payload, "status": "secret"}):
            file.write_text(json.dumps(malformed))
            self.assertEqual(read(self.root), [])
        file.write_bytes(b"x" * (128*1024+1))
        self.assertEqual(read(self.root), [])
        with lease(self.folder.parent / "ledger.lock"):
            self.assertIsNone(save(self.root, sample()))
        self.assertEqual(file.stat().st_size, 128*1024+1)

    def test_bounded_rotation_and_latest_failure_invalidates_prior_success(self):
        with patch("verification.ledger.LIMIT", 3):
            for _ in range(4):
                self.assertIsNotNone(save(self.root, sample()))
            failed = sample()
            failed["status"] = "failed"
            failed["plans"][0]["results"][1].update(status="failed", exitCode=1)
            self.assertIsNotNone(save(self.root, failed))
            self.assertEqual(len(read(self.root)), 3)
            self.assertEqual(len(list(self.folder.glob("*.json"))), 3)
            self.assertFalse(reusable(self.root, SCOPE, "verify", "feature", "d"*64))

    def test_ambiguous_or_incomplete_receipts_fail_closed(self):
        run = save(self.root, sample())
        path = self.folder / (run + ".json")
        raw = path.read_text()
        path.write_text('{"status":"failed",' + raw[1:])
        self.assertEqual(read(self.root), [])
        malformed = json.loads(raw)
        del malformed["plans"][0]["results"][1]["exitCode"]
        path.write_text(json.dumps(malformed))
        self.assertFalse(reusable(self.root, SCOPE, "verify", "feature", "d"*64))
        path.write_text(raw)
        expected = ("rust.test", "l10n.check", "l10n.test")
        self.assertFalse(reusable(self.root, SCOPE, "verify", "feature", "d"*64, expected))

    def test_real_runner_never_uses_results_outside_approved_deterministic_subset(self):
        keys = ("rust.test", "l10n.check", "flutter.test", "server.test")
        steps = [Step(k, ("python", "fake")) for k in keys]
        with patch("verification.run.invoke", return_value=0) as invoked:
            rows = execute(steps, self.root, reuse=set(keys))
        self.assertEqual(invoked.call_count, 3)
        self.assertEqual([r["id"] for r in rows if r.get("reused")], ["l10n.check"])

    def test_full_runs_need_fresh_checks_and_dry_run_never_creates_receipts(self):
        steps = parse(["test", "--flutter", "--dry-run", "--reuse"])
        report_for(self.root, steps)
        self.assertFalse(self.folder.exists())
        with self.assertRaises(ValueError):
            parse(["verify", "--full", "--reuse"])
        with self.assertRaises(ValueError):
            parse(["verify", "--level", "release", "--reuse"])


if __name__ == "__main__":
    unittest.main()
