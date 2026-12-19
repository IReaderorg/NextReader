"""Deterministic resource scheduling and evidence tests without an SDK."""
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from verification import VerificationError
from verification.cli import parse
from verification.plan import Step
from verification.run import execute


class Scheduling(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_two_independent_lanes_with_a_stable_result_order(self):
        steps = [Step("rust.test", ("cargo", "test")), Step("flutter.test", ("flutter", "test")),
                 Step("tooling.architecture", ("python", "checks"))]
        both = threading.Barrier(2)
        def run(step, root):
            if step.key != "tooling.architecture":
                both.wait(timeout=10)
            return 0
        with patch("verification.run.invoke", side_effect=run):
            report = execute(steps, self.root, jobs=2)
        self.assertEqual([r["id"] for r in report], [s.key for s in steps])
        self.assertTrue(all(r["status"] == "passed" for r in report))
        self.assertTrue(all(r["waitMs"] >= 0 for r in report))

    def test_owning_a_target_excludes_tests_builds_and_consumer_until_release(self):
        from verification.resources import groups
        names = ("rust.test", "server.test", "server.build", "web.lan",
                 "rust.clippy", "cli.test", "sources.test")
        self.assertTrue(all("cargo" in groups(k) for k in names))
        names = ("native.windows", "native.android", "flutter.pub",
                 "flutter.analyze", "flutter.test", "web.build",
                 "android.build", "android.unit", "windows.package")
        self.assertTrue(all("flutter" in groups(k) for k in names))
        self.assertIn("device", groups("native.android"))
        self.assertTrue(set(groups("rust.test")).isdisjoint(groups("flutter.test")))
        self.assertIn("exclusive", groups("performance.regression"))
        self.assertIn("exclusive", groups("new.unknown"))

    def test_failure_blocks_only_dependents_and_never_uses_an_unavailable_tool(self):
        run_order = []
        steps = [Step("server.build", ("cargo", "build")),
                 Step("web.lan", ("python", "lan"), requires=("server.build",)),
                 Step("native.windows", ("tool",), unavailable="Missing platform."),
                 Step("flutter.test", ("flutter", "test")),
                 Step("rust.test", ("cargo", "test"))]
        def run(step, root):
            run_order.append(step.key)
            return int(step.key == "server.build")
        with patch("verification.run.invoke", side_effect=run):
            report = execute(steps, self.root, jobs=2)
        self.assertEqual([r["status"] for r in report],
                         ["failed", "blocked", "unavailable", "passed", "passed"])
        self.assertEqual(set(run_order), {"server.build", "rust.test", "flutter.test"})

    def test_reverse_prerequisite_order_is_valid_but_bad_graph_never_runs(self):
        setup = Step("flutter.pub", ("flutter", "pub"))
        tests = Step("flutter.test", ("flutter", "test"), requires=("flutter.pub",))
        with patch("verification.run.invoke", return_value=0) as run:
            self.assertTrue(all(r["status"] == "passed"
                                for r in execute([tests, setup], self.root, jobs=2)))
            self.assertEqual([call.args[0] for call in run.call_args_list], [setup, tests])
            for bad in ([tests], [setup, setup],
                        [tests, Step("flutter.pub", ("tool",), requires=("flutter.test",))]):
                with self.assertRaises(VerificationError):
                    execute(bad, self.root, jobs=2)
            self.assertEqual(run.call_count, 2)

    def test_resources_are_serialized_across_distinct_runners(self):
        from verification.resources import reserve
        with reserve(self.root, ("cargo",)) as acquired:
            self.assertTrue(acquired)
            with reserve(self.root, ("cargo",)) as acquired:
                self.assertFalse(acquired)
            with reserve(self.root, ("flutter",)) as acquired:
                self.assertTrue(acquired)
        with reserve(self.root, ("cargo",)) as acquired:
            self.assertTrue(acquired)

    def test_limits_are_conservative_and_explicit_serial_is_kept(self):
        from verification.resources import Budget
        for readings in ((1, 15000, 30000), (12, None, 30000), (8, 3200, 100000),
                         (12, 15000, 512), (12, 15000, None)):
            self.assertEqual(Budget(*readings).capacity(None), 1)
        roomy = Budget(12, 14000, 40000)
        self.assertEqual(roomy.capacity(None), 3)
        self.assertEqual(roomy.capacity(2), 2)
        self.assertEqual(roomy.capacity(1), 1)
        self.assertEqual(Budget(12, 7800, 8000).capacity(None), 2)
        self.assertNotIn(str(self.root), json.dumps(roomy.describe(1)))

    def test_new_parallelism_flags_accept_only_bounded_worker_counts(self):
        self.assertIsNone(parse(["test", "--flutter"]).jobs)
        for value in (1, 2, 3):
            self.assertEqual(parse(["test", "--jobs", str(value)]).jobs, value)
        for value in ("0", "4", "-1", "secret-marker"):
            with self.assertRaises(VerificationError) as error:
                parse(["test", "--jobs", value])
            self.assertNotIn(value, str(error.exception))

    def test_unknown_steps_fall_back_to_exclusive_operation(self):
        running = set()
        lock = threading.Lock()
        steps = [Step("rust.test", ("tool",)), Step("flutter.test", ("tool",)),
                 Step("unknown", ("tool",))]
        def run(step, _root):
            with lock:
                self.assertFalse("unknown" in running)
                if step.key == "unknown":
                    self.assertFalse(running)
                running.add(step.key)
            with lock:
                running.remove(step.key)
            return 0
        with patch("verification.run.invoke", side_effect=run):
            execute(steps, self.root, jobs=3)


if __name__ == "__main__":
    unittest.main()
