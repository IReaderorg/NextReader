"""Reproduce a Cargo failure without printing diagnostics or program arguments."""
import contextlib
import io
import json
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

from verification import VerificationError, cli
from verification.plan import Step
from verification.run import execute


ROOT = Path(__file__).resolve().parents[1]


class FailedCargoSuite(TestCase):
    def report(self, raw, *, key="rust.test", code=101):
        argv = ("cargo", "clippy" if key == "rust.clippy" else "test", "--workspace")
        step = Step(key, argv, "engine")
        paths = "engine/tests/storage.rs\0engine/cli/tests/checkout.rs\0"
        stream = io.StringIO()
        with patch("verification.run.reserve", side_effect=lambda *a: contextlib.nullcontext(True)), \
                patch("verification.run.subprocess.run") as ordinary, \
                patch("verification.failures.subprocess.Popen") as popen, \
                patch("verification.failures._git",
                      side_effect=lambda *a: a[-1] + "\0" if a[-1] in paths.split("\0") else ""), \
                contextlib.redirect_stderr(stream):
            ordinary.return_value.returncode = code
            child = popen.return_value.__enter__.return_value
            child.stdout = io.BytesIO(raw)
            child.wait.return_value = code
            row, = execute([step], ROOT, events=cli._progress)
        self.assertEqual(row["exitCode"], code)
        self.assertNotIn("sensitive", json.dumps(row) + stream.getvalue())
        self.assertNotIn(str(ROOT), json.dumps(row) + stream.getvalue())
        self.progress = stream.getvalue()
        return row.get("hint", "")

    def test_workspace_exposes_only_the_tracked_integration_target(self):
        line = b"error: test failed, to rerun pass `-p nextreader_cli --test checkout`\r\n"
        hint = self.report(b"sensitive\n" + line + b"sensitive assertion\n")
        self.assertIn("cargo test --locked -p nextreader_cli --test checkout", hint)
        self.assertIn(hint, self.progress)

    def test_clippy_preserves_warnings_as_errors(self):
        raw = (b"sensitive path\nerror: could not compile `nextreader_engine` "
               b'(test "storage") due to 18 previous errors\n')
        hint = self.report(raw, key="rust.clippy")
        self.assertIn("cargo clippy --locked -p nextreader_engine --test storage -- -D warnings", hint)
        self.assertIn(hint, self.progress)

    def test_library_test_build_includes_the_test_configuration(self):
        raw = b"error: could not compile `nextreader_server` (lib test) due to 1 previous error\n"
        self.assertIn("--tests -- -D warnings", self.report(raw, key="rust.clippy"))
        self.assertIn("--lib", self.report(raw))

    def test_failed_track_lookup_keeps_the_package_only(self):
        raw = b"error: test failed, to rerun pass `-p nextreader_engine --test storage`\n"
        with patch("verification.failures._fields", side_effect=VerificationError("sensitive")):
            hint = self.report(raw)
        self.assertTrue(hint.endswith("-p nextreader_engine"))

    def test_local_target_and_package_are_validated_separately(self):
        for token in ("sensitive", "storage"):
            raw = f"error: test failed, to rerun pass `-p nextreader_cli --test {token}`\n"
            hint = self.report(raw.encode(), key="cli.test")
            self.assertIn("cargo test --locked -p nextreader_cli", hint)
            self.assertNotIn("--test", hint)

    def test_untrusted_or_incomplete_summaries_do_not_supply_commands(self):
        line = b"error: test failed, to rerun pass `-p nextreader_engine --lib`"
        for raw in [b"", line, line + b" sensitive\n", b"!" * 8192 + line + b"\n",
                    line.replace(b"nextreader_engine", b"sensitive") + b"\n",
                    line.replace(b"--lib", b"--test ../../sensitive") + b"\n"]:
            self.assertNotIn("cargo test", self.report(raw))
            self.assertNotIn("cargo test", self.progress)
        self.assertIn("-p nextreader_engine --lib", self.report(b"!" * 50000 + b"\n" + line + b"\n"))
        self.assertEqual(self.report(line + b"\n", code=0), "")
        self.assertNotIn("cargo test", self.progress)
