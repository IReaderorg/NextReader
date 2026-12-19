"""Receipt fixtures exercise reporting only. No project commands are executed."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import dev_metrics as metrics
from verification import ledger


def row(key, start, duration, *, wait=0, contended=False, status="passed", reused=False):
    return {"id": key, "status": status, "startedMs": start, "elapsedMs": duration,
            "waitMs": wait, "contended": contended, "reused": reused,
            "exitCode": 0 if status == "passed" else 1}


def receipt(number=1, *, checks=None, duration=100, jobs=2, level="feature", clean=True):
    if checks is None:
        checks = [row("server.build", 10, 50, wait=10, contended=True),
                  row("rust.test", 20, 50, wait=20), row("flutter.test", 75, 20)]
    passed = all(result["status"] == "passed" for result in checks)
    return {
        "schemaVersion": 1, "owner": "nextreader.verification.v1", "runId": f"{number:032x}",
        "recordedAtMs": 1_800_000_000_000 + 1_000 * number, "command": "verify",
        "status": "passed" if passed else "failed",
        "evidence": {"version": 1, "revision": "a" * 40, "inputDigest": "b" * 64,
                     "environmentDigest": "c" * 64, "clean": clean, "unchanged": True},
        "plans": [{"level": level, "recipeDigest": "d" * 64, "elapsedMs": duration,
                   "capacity": {"jobs": jobs, "requested": jobs, "threads": 4,
                                "availableMemoryMiB": None, "freeDiskMiB": 256},
                   "results": checks}],
    }


class MetricsTests(unittest.TestCase):
    def call(self, records, *arguments, expected=0, human=False):
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = metrics.main([*arguments, *([] if human else ["--json"])], reader=lambda _: records)
        self.assertEqual(code, expected, stdout.getvalue())
        self.assertEqual(stderr.getvalue(), "")
        self.assertNotIn("sensitive-example", stdout.getvalue())
        if human:
            return stdout.getvalue()
        report = json.loads(stdout.getvalue())
        self.assertEqual(report["schemaVersion"], 1)
        self.assertEqual(report["command"], "metrics")
        return report

    def test_real_private_ledger_and_terminal_summary(self):
        with tempfile.TemporaryDirectory() as temporary, patch.object(metrics, "ROOT", Path(temporary)):
            sample = receipt(checks=[row("l10n.test", 0, 0, reused=True), row("rust.test", 4, 8)])
            sample["plans"][0]["results"][1]["hint"] = "sensitive-example"
            saved = ledger.save(metrics.ROOT, sample)
            self.assertTrue(saved)
            out = io.StringIO()
            with redirect_stdout(out):
                self.assertEqual(metrics.main(["bottlenecks"]), 0)
            text = out.getvalue()
            for word in (saved, "rust.test", "idle", "wait", "reused", "mixed"):
                self.assertIn(word, text)
            self.assertNotIn(temporary, text)
            self.assertNotIn("sensitive-example", text)
            self.assertNotIn("None", text)
            self.assertEqual(len(ledger.read(metrics.ROOT)), 1)

    def test_build_and_test_latency_are_separate_and_limit_newest_first(self):
        newest = receipt(2)
        newest["plans"][0]["results"][0]["hint"] = "sensitive-example"
        builds = self.call([newest, receipt(1)], "builds", "--limit", "1")
        self.assertEqual(builds["runs"][0]["runId"], newest["runId"])
        self.assertEqual(len(builds["runs"]), 1)
        self.assertEqual(builds["execution"], {"count": 1, "totalMs": 50, "p50Ms": 50, "p95Ms": 50})
        self.assertEqual(builds["contributors"][0]["id"], "server.build")
        tests = self.call([newest, receipt(1)], "tests")
        self.assertEqual(tests["execution"], {"count": 4, "totalMs": 140, "p50Ms": 20, "p95Ms": 50})
        self.assertEqual([r["id"] for r in tests["contributors"]], ["rust.test", "flutter.test"])
        self.assertIn("rust.test", self.call([newest], "tests", human=True))

    def test_parallel_intervals_use_their_union_and_wait_is_distinct_from_contention(self):
        report = self.call([receipt()], "bottlenecks")
        self.assertEqual(report["execution"]["totalMs"], 120)
        self.assertEqual(report["verification"]["totalMs"], 100)
        self.assertEqual(report["estimatedIdle"]["totalMs"], 20)
        self.assertEqual(report["readyWait"]["totalMs"], 30)
        self.assertEqual(report["contendedChecks"], 1)
        self.assertEqual(report["contentionSamples"], 3)
        self.assertEqual(report["longestWaits"][0]["id"], "rust.test")
        self.assertEqual(report["outcomes"]["passed"], 3)
        self.assertIn("cache", " ".join(report["limitations"]).lower())

    def test_unavailable_fields_never_materialize_as_measurements(self):
        record = receipt(checks=[{"id": "rust.test", "status": "passed", "elapsedMs": 15}])
        report = self.call([record], "bottlenecks")
        for group in ("readyWait", "estimatedIdle"):
            self.assertEqual(report[group]["count"], 0)
            self.assertIsNone(report[group]["totalMs"])
        self.assertIsNone(report["contendedChecks"])
        self.assertEqual(report["longestWaits"], [])
        self.assertEqual(self.call([record], "builds")["status"], "unavailable")
        self.assertEqual(self.call([], "tests")["status"], "unavailable")

    def test_failures_blocked_and_reused_checks_do_not_become_fast_passes(self):
        records = [receipt(checks=[
            row("l10n.test", 0, 0, reused=True), row("flutter.test", 12, 8, status="failed"),
            {"id": "android.unit", "status": "blocked", "elapsedMs": 0, "waitMs": 0},
            {"id": "native.windows", "status": "unavailable", "elapsedMs": 0},
        ])]
        report = self.call(records, "tests")
        self.assertEqual(report["execution"]["count"], 1)
        self.assertEqual(report["execution"]["totalMs"], 8)
        self.assertEqual(report["outcomes"], {"passed": 0, "reused": 1, "failed": 1,
                                             "unavailable": 1, "blocked": 1})
        self.assertEqual(report["reusePercent"], 50)

    def test_retries_variability_and_repeats_are_observations_on_matching_inputs_only(self):
        def check(index, status="passed"):
            return receipt(index, checks=[row("rust.test", 0, 1, status=status)])

        changed, unstable = check(5, "failed"), check(6, "failed")
        changed["evidence"]["environmentDigest"] = "f" * 64
        unstable["evidence"]["unchanged"] = False
        records = [unstable, changed, check(4), check(3), check(2, "failed"), check(1, "failed")]
        report = self.call(records, "bottlenecks")
        self.assertEqual(report["repetition"], {"afterFailure": 2, "recovered": 1,
                                                "repeatPasses": 1, "mixedOutcomeGroups": 1})
        self.assertEqual(report["changedRuns"], 1)
        self.assertEqual(report["contributors"][0]["mixedOutcomeGroups"], 1)
        self.assertEqual(report["outcomes"]["failed"], 4)

    def test_overlap_or_different_check_order_never_implies_a_retry(self):
        first, second = receipt(1), receipt(2)
        first["plans"][0]["results"][0]["status"] = "failed"
        first["status"] = "failed"
        second["recordedAtMs"] = first["recordedAtMs"] + 20
        report = self.call([second, first], "bottlenecks")
        self.assertEqual(report["repetition"]["afterFailure"], 0)
        second["recordedAtMs"] += 500
        second["plans"][0]["results"].reverse()
        report = self.call([second, first], "bottlenecks")
        self.assertEqual(report["repetition"]["mixedOutcomeGroups"], 0)

    def compare(self, before, after, *, expected=0):
        return self.call([after, before], "compare", "--before", before["runId"],
                         "--after", after["runId"], expected=expected)

    def test_comparison_uses_wall_time_and_allows_only_degree_of_parallelism_to_change(self):
        before, after = receipt(1, duration=160, jobs=1), receipt(2, duration=100, jobs=2)
        for row_, start in zip(before["plans"][0]["results"], [10, 70, 125]):
            row_["startedMs"] = start
        report = self.compare(before, after)
        self.assertEqual(report["status"], "ok")
        self.assertEqual(report["before"]["wallMs"], 160)
        self.assertEqual(report["after"]["wallMs"], 100)
        self.assertEqual(report["after"]["jobs"], [2])
        self.assertEqual(report["deltaMs"], -60)
        self.assertEqual(report["changePercent"], -37.5)
        self.assertEqual(report["speedup"], 1.6)
        self.assertEqual(report["before"]["checkMs"], report["after"]["checkMs"])
        self.assertEqual(report["after"]["idleMs"], 20)
        self.assertEqual(report["contributors"][0]["deltaMs"], 0)
        self.assertEqual(report["evidenceScope"], "clean")
        self.assertTrue(report["eligibleForPublication"])

    def test_uncommitted_stable_comparison_is_local_only(self):
        report = self.compare(receipt(1, clean=False), receipt(2, clean=False))
        self.assertEqual(report["evidenceScope"], "local-uncommitted")
        self.assertFalse(report["eligibleForPublication"])

    def test_uncertain_or_incompatible_inputs_cannot_publish_a_speedup(self):
        for mutate in [
            lambda r: r["evidence"].update(clean=False),
            lambda r: r["evidence"].update(unchanged=False),
            lambda r: r["evidence"].update(inputDigest="f" * 64),
            lambda r: r["evidence"].update(environmentDigest="f" * 64),
            lambda r: r["evidence"].update(revision="f" * 40),
            lambda r: r.update(command="test"), lambda r: r.update(status="failed"),
            lambda r: r["plans"][0].update(level="milestone"),
            lambda r: r["plans"][0].update(recipeDigest="1" * 64),
            lambda r: r["plans"][0]["results"].pop(),
            lambda r: r["plans"][0]["results"][0].update(reused=True),
            lambda r: r["plans"][0]["results"][0].update(status="blocked"),
            lambda r: r["plans"][0]["results"][0].update(exitCode=1),
            lambda r: r["plans"][0]["capacity"].update(threads=99),
            lambda r: r["plans"][0].update(elapsedMs=0),
        ]:
            with self.subTest(mutation=mutate):
                after = receipt(2)
                mutate(after)
                report = self.compare(receipt(1), after, expected=1)
                self.assertEqual(report["status"], "incompatible")
                self.assertNotIn("speedup", report)
                self.assertTrue(report["reasons"])

    def test_multi_plan_reports_keep_broad_timings_separate_and_reject_partial_pairs(self):
        first, second = receipt(1), receipt(2)
        for record in (first, second):
            broad = receipt(level="milestone", duration=160)
            record["plans"].extend(broad["plans"])
        second["plans"][1]["results"][0].update(elapsedMs=99)
        report = self.compare(first, second)
        self.assertEqual(report["before"]["wallMs"], 260)
        self.assertEqual(report["contributors"][0], {
            "id": "server.build", "level": "milestone", "beforeMs": 50, "afterMs": 99, "deltaMs": 49,
        })
        summary = self.call([second, first], "bottlenecks")
        self.assertEqual(summary["plansByLevel"]["feature"]["p50Ms"], 100)
        self.assertEqual(summary["plansByLevel"]["milestone"]["p95Ms"], 160)
        second["plans"].pop()
        self.assertIn("differentChecks", self.compare(first, second, expected=1)["reasons"])

    def test_native_device_identity_is_unknown_but_android_builds_remain_comparable(self):
        for key in ("android.build", "android.unit", "android.package", "native.android"):
            with self.subTest(key=key):
                records = [receipt(n, checks=[row(key, 0, 5)]) for n in (1, 2)]
                result = self.compare(*records, expected=1 if key == "native.android" else 0)
                if key == "native.android":
                    self.assertIn("unknownDevice", result["reasons"])
                    observations = self.call(list(reversed(records)), "bottlenecks")
                    self.assertEqual(observations["repetition"]["repeatPasses"], 0)

    def test_missing_receipts_and_invalid_arguments_are_safe(self):
        missing = self.call([], "compare", "--before", "a" * 32, "--after", "b" * 32, expected=1)
        self.assertEqual(missing["status"], "unavailable")
        for arguments in (["builds", "--limit", "0"], ["tests", "--limit", "65"],
                          ["compare", "--before", "sensitive-example", "--after", "0" * 32],
                          ["compare", "--before", "a" * 32, "--after", "a" * 32],
                          ["bottlenecks", "--before", "a" * 32], ["sensitive-example"]):
            self.assertEqual(self.call([], *arguments, expected=2)["status"], "error")


if __name__ == "__main__":
    unittest.main()
