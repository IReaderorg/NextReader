"""Only tracked test files may be named when the Flutter suite fails."""
import contextlib
import io
import json
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

from verification import cli
from verification.plan import Step
from verification.run import execute


ROOT = Path(__file__).resolve().parents[1]
CASE = "test/bridge/http_api_test.dart"


class FailedFlutterSuite(TestCase):
    def setUp(self):
        # A simulated launcher owns no SDK output. It can run during the real
        # Flutter suite and must never wait for the coordinator's SDK lease.
        self.enterContext(patch("verification.run.reserve",
                                side_effect=lambda *args: contextlib.nullcontext(True)))

    def report(self, text, code=1):
        step = Step("flutter.test", ("flutter", "test", "--reporter", "expanded"), "app")
        with patch("verification.run.shutil.which", return_value="flutter"), \
                patch("verification.run.subprocess.run") as ordinary, \
                patch("verification.failures.subprocess.Popen") as popen, \
                patch("verification.failures._git", return_value=f"app/{CASE}\0"):
            ordinary.return_value.returncode = code
            child = popen.return_value.__enter__.return_value
            child.stdout = io.BytesIO(text)
            child.wait.return_value = code
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                row = execute([step, Step("native.windows", ("tool",))], ROOT,
                              events=cli._progress)[0]
            self.progress = stderr.getvalue()
            self.assertNotIn("sensitive", self.progress)
            self.assertNotIn(str(ROOT), self.progress)
        self.assertEqual(row["exitCode"], code)
        self.assertNotIn("sensitive", json.dumps(row))
        self.assertNotIn(str(ROOT), json.dumps(row))
        return row

    def test_only_allowlisted_suite_paths_survive_a_failing_summary(self):
        raw = f"Failing tests:\n  {ROOT}/app/{CASE}: sensitive description\n".encode()
        row = self.report(raw + raw + b"  test/sensitive_test.dart: sensitive\n")
        self.assertEqual(row["status"], "failed")
        self.assertEqual(row["hint"].count(CASE), 1)
        self.assertIn("flutter test --no-pub", row["hint"])

    def test_progress_shows_the_same_safe_replay_before_remaining_native_work(self):
        raw = f"Failing tests:\n  {ROOT}/app/{CASE}: sensitive\n".encode()
        row = self.report(raw)
        self.assertIn(row["hint"], self.progress)
        self.assertLess(self.progress.index(row["hint"]),
                        self.progress.index("native.windows started"))
        self.assertEqual(self.progress.count(CASE), 1)

    def test_windows_separators_and_partial_overlong_logs(self):
        path = (ROOT / "app" / CASE).as_posix().replace("/", "\\")
        raw = b"\xff" * 50_000 + b"\nFailing tests:\r\n" + f"  {path}: sensitive\r\n".encode()
        self.assertIn(CASE, self.report(raw)["hint"])

    def test_untracked_external_missing_and_traversal_paths_fall_back(self):
        for raw in [b"", b"sensitive", b"Failing tests:\n  test/sensitive_test.dart: X\n",
                    f"Failing tests:\n  ../app/{CASE}: sensitive\n".encode(),
                    f"Failing tests:\n  X:/sensitive/app/{CASE}: X\n".encode(),
                    f"  {ROOT}/app/{CASE}: sensitive\n".encode()]:
            self.assertNotIn(CASE, self.report(raw)["hint"])
            self.assertNotIn("flutter test --no-pub", self.progress)

    def test_child_result_is_authoritative_even_if_logs_mention_failures(self):
        raw = f"Failing tests:\n  {ROOT}/app/{CASE}: sensitive\n".encode()
        self.assertNotIn("hint", self.report(raw, 0))
        self.assertNotIn("flutter test --no-pub", self.progress)
