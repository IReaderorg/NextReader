"""Critical-path scheduling and private progress with synthetic tools only."""
from concurrent.futures import wait
from contextlib import nullcontext, redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from verification import cli
from verification.evidence import InputSnapshot
from verification.plan import Step
from verification.resources import Budget
from verification.run import execute


class NativeCost(unittest.TestCase):
    def setUp(self):
        self.invoke = self.enterContext(patch("verification.run.invoke", return_value=0))
        for name, value in (
            ("build_cache.maintain", None),
            ("verification.run.reserve", nullcontext(True)),
            ("verification.cli.capture", InputSnapshot("rev", "src", "env", True)),
            ("verification.cli.Budget.measure", Budget(8, 16000, 20000)),
            ("verification.cli.ledger.save", None),
            ("verification.plan.shutil.which", None),
        ):
            self.enterContext(patch(name, return_value=value))

    def test_native_milestone_starts_flutter_with_tooling_preserving_plan_and_guard(self):
        steps = [Step("tooling.verification", ("tool",)), Step("rust.test", ("cargo",)),
                 Step("flutter.pub", ("flutter",)),
                 Step("flutter.test", ("flutter",), requires=("flutter.pub",)),
                 Step("native.android", ("probe",)), Step("native.windows", ("tool",))]
        admissions = []
        rows = execute(steps, Path("."), jobs=2, progress=admissions.append)
        self.assertEqual(set(admissions[:2]), {"tooling.verification", "flutter.pub"})
        self.assertEqual([row["id"] for row in rows], [step.key for step in steps])
        self.assertEqual(self.invoke.call_count, len(steps))
        self.assertTrue(all(row["status"] == "passed" for row in rows))
        self.invoke.reset_mock()
        execute(steps, Path("."), jobs=1)
        self.assertEqual([call.args[0] for call in self.invoke.call_args_list], steps)

    def test_failure_reports_only_fixed_labels_and_keeps_independent_checks(self):
        self.invoke.side_effect = lambda step, root: int(step.key == "flutter.pub")
        steps = [Step("flutter.pub", ("flutter",)),
                 Step("flutter.test", ("flutter",), requires=("flutter.pub",)),
                 Step("native.windows", ("tool",), unavailable="private/path detail"),
                 Step("private/path", ("tool",)), Step("rust.test", ("cargo",))]
        err = io.StringIO()
        with redirect_stderr(err):
            rows = execute(steps, Path("."), jobs=2, events=cli._progress)
        self.assertEqual([row["status"] for row in rows],
                         ["failed", "blocked", "unavailable", "passed", "passed"])
        self.assertNotIn("private", err.getvalue())
        self.assertIn("flutter.test blocked 0ms", err.getvalue())
        self.assertIn("check passed ", err.getvalue())
        self.assertEqual(self.invoke.call_count, 3)

    def verify(self, *extra):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = cli.main(["verify", "--native", "--device", "private-serial", "--json", *extra])
        combined = out.getvalue() + err.getvalue()
        self.assertNotIn("private-serial", combined)
        self.assertNotIn("private/path", combined)
        return code, json.loads(out.getvalue()), err.getvalue()

    def test_json_stays_quiet_by_default_and_dry_run_never_claims_activity(self):
        code, report, err = self.verify()
        self.assertEqual((code, report["status"], err), (0, "passed", ""))
        self.invoke.reset_mock()
        code, report, err = self.verify("--progress", "--dry-run")
        self.assertEqual((code, report["status"], err), (0, "planned", ""))
        self.invoke.assert_not_called()

    def test_json_stage_progress_never_includes_argv_logs_or_startup_exceptions(self):
        self.invoke.side_effect = OSError("private/path detail")
        code, report, err = self.verify("--progress")
        self.assertEqual((code, report["status"]), (1, "failed"))
        self.assertRegex(err, r"^native\.android started 0ms\nnative\.android failed \d+ms\n$")
        self.assertNotIn("argv", err)

    def test_closed_progress_stream_does_not_change_the_result(self):
        closed = io.StringIO()
        closed.close()
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(closed):
            code = cli.main(["test", "--native", "--device", "synthetic", "--json", "--progress"])
        self.assertEqual((code, json.loads(out.getvalue())["status"]), (0, "passed"))

    def test_unfinished_probe_heartbeats_without_polling_the_sdk(self):
        now = 0

        def delayed(futures, *, return_when, timeout=None):
            nonlocal now
            if now == 0 and timeout:
                now += timeout
                return set(), set(futures)
            return wait(futures, return_when=return_when)

        with patch("verification.run.time") as clock, patch("verification.run.wait", delayed):
            clock.monotonic.side_effect = lambda: now
            code, report, err = self.verify("--progress")
        self.assertEqual((code, report["status"]), (0, "passed"))
        self.assertIn("native.android running 30000ms\n", err)
        self.assertRegex(err, r"native\.android passed \d+ms\n$")
        self.invoke.assert_called_once()

    def test_progress_also_explains_wait_for_another_runner(self):
        now = 0

        def advance(_delay):
            nonlocal now
            now += 30

        with patch("verification.run.time") as clock, patch(
            "verification.run.reserve", side_effect=[nullcontext(False), nullcontext(True)]
        ):
            clock.monotonic.side_effect = lambda: now
            clock.sleep.side_effect = advance
            code, report, err = self.verify("--progress")
        self.assertEqual((code, report["status"]), (0, "passed"))
        self.assertTrue(err.startswith("native.android waiting 30000ms\n"))
        self.assertEqual(report["plans"][0]["results"][0]["waitMs"], 30000)
        self.invoke.assert_called_once()
