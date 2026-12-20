"""Only simulated output and app-owned handoff messages. Never invokes adb."""
import contextlib
import hashlib
import io
import unittest
from unittest.mock import patch

import android_speech_probe as probe


class SilentSpeechProbeTests(unittest.TestCase):
    def setUp(self):
        guard = patch("subprocess.run", side_effect=AssertionError("device"))
        guard.start()
        self.addCleanup(guard.stop)
        self.run_id = "a" * 32

    def result(self, synth="passed", code="-1", name=None):
        value = f"{name or self.run_id}:{self.proof}:controls:{synth}"
        return f"INSTRUMENTATION_RESULT: speech={value}\nINSTRUMENTATION_CODE: {code}\n".encode()

    def test_receipt_build_controls_and_synthesis_are_all_required(self):
        self.proof = "0"*64
        valid = self.result()
        self.assertEqual(probe.outcome(valid, self.run_id, self.proof), "passed")
        self.assertEqual(probe.outcome(self.result("blocked"), self.run_id, self.proof), "blocked")
        for stage in ("engine", "local", "language", "selection", "changed",
                      "timeout", "init", "service", "unlisted"):
            message = "blocked." + stage
            self.assertEqual(probe.outcome(self.result(message), self.run_id, self.proof), message)
        with self.assertRaises(probe.Refused):
            probe.outcome(self.result("blocked.user-voice"), self.run_id, self.proof)
        for bad in (b"", valid + valid, self.result(code="0"), self.result(name="c"*32),
                    valid.replace(b"controls", b"skipped"), self.result("unknown"),
                    valid.replace(self.proof.encode(), b"b"*64), valid + b"x"*16385):
            with self.assertRaises(probe.Refused):
                probe.outcome(bad, self.run_id, self.proof)

    def test_private_transfer_to_named_instrumentation_with_no_global_controls(self):
        calls = []
        def adb(*args, payload=None, **options):
            calls.append(args)
            if args == ("shell", "am", "get-current-user"):
                return b"0\n"
            if args[:4] == ("shell", "pm", "list", "packages"):
                return ("package:" + probe.PACKAGE + "\n").encode()
            if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE):
                if payload is None:
                    return b"fresh\n"
                self.challenge = payload.strip()
                self.proof = hashlib.sha256(self.challenge).hexdigest()
                return b""
            if args == ("shell", "am", "instrument", "--user", "0", "-w", probe.COMPONENT):
                self.assertIn("dev.nextreader.app.probe.voice/", probe.COMPONENT)
                self.assertIn("SpeechProbe", probe.COMPONENT)
                self.assertLessEqual(options["timeout"], 90)
                return self.result()
            self.fail("unexpected action")

        logs = io.StringIO()
        with contextlib.redirect_stdout(logs), patch("android_probe_host._trusted", return_value=True):
            self.assertEqual(probe.exercise(adb, self.run_id), "passed")
        report = repr(calls) + logs.getvalue()
        self.assertNotIn(self.challenge.decode(), report)
        self.assertNotIn(self.proof, report)
        self.assertFalse(any("keyevent" in args or "settings" in args for args in calls))
        self.assertEqual(sum("instrument" in args for args in calls), 1)
        self.assertIn("unlink cache/speech-", calls[-1][-1])

    def test_foreign_profile_and_invalid_run_id_fail_before_launch(self):
        def adb(*args, **_):
            if args == ("shell", "am", "get-current-user"):
                return b"0\n"
            if args[:4] == ("shell", "pm", "list", "packages"):
                return ("package:" + probe.PACKAGE + "\n").encode()
            if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE):
                return b"foreign\n"
            self.fail("no launch allowed")

        with self.assertRaises(probe.Refused), patch("android_probe_host._trusted", return_value=True):
            probe.exercise(adb, self.run_id)
        with self.assertRaises(probe.Refused):
            probe.exercise(lambda *_: self.fail("invalid run"), "../unsafe")


if __name__ == "__main__":
    unittest.main()
