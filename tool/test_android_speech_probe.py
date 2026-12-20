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

    def test_documents_require_a_separate_receipt_for_all_cases(self):
        self.proof = "0"*64
        prefix = f"INSTRUMENTATION_RESULT: documents={self.run_id}:{self.proof}:"
        def result(status):
            return (prefix + status + "\nINSTRUMENTATION_CODE: -1\n").encode()

        valid = result("verified.8")
        self.assertEqual(probe.outcome(valid, self.run_id, self.proof, documents=True), "verified.8")
        self.assertEqual(probe.outcome(result("blocked.api"), self.run_id, self.proof,
                                       documents=True), "blocked.api")
        with self.assertRaises(probe.Refused):
            probe.outcome(valid, self.run_id, self.proof)
        for bad in (self.result(), b"", valid + valid, result("verified.7"), result("blocked"),
                    result("passed"), valid.replace(b"-1", b"0"), valid.replace(b"a"*32, b"b"*32),
                    valid.replace(b"0"*64, b"1"*64), valid + b"x"*16385):
            with self.assertRaises(probe.Refused):
                probe.outcome(bad, self.run_id, self.proof, documents=True)

    def test_document_launcher_distinguishes_blocked_api_and_runs_no_speech(self):
        argv = ["instrument", "--device", "synthetic", "--run", self.run_id, "--documents"]
        for status, exit_code in [
            (None, 0), ("verified.8", 0), ("blocked.api", 2), (probe.Refused(), 1),
            ("passed", 1), ("focus.v1", 1), ("verified.7", 1), ("blocked", 1),
        ]:
            output = io.StringIO()
            options = argv + (["--preflight"] if status is None else [])
            with contextlib.ExitStack() as stack:
                stack.enter_context(contextlib.redirect_stdout(output))
                stack.enter_context(patch("sys.argv", options))
                scope = stack.enter_context(patch.object(probe, "scope"))
                adb = stack.enter_context(patch.object(probe, "device")).return_value
                preflight = stack.enter_context(patch.object(probe, "preflight"))
                exercise = stack.enter_context(patch.object(probe, "exercise", side_effect=[status]))
                self.assertEqual(probe.main(), exit_code)
                scope.assert_called_once_with("speech")
                if status is None:
                    preflight.assert_called_once_with(adb, "speech")
                    exercise.assert_not_called()
                else:
                    exercise.assert_called_once_with(adb, self.run_id, documents=True)
            report = output.getvalue()
            self.assertNotIn(self.run_id, report)
            self.assertNotRegex(report, "(?i)speech|media3|synthesis|TTS")
            self.assertEqual("Verified" in report, status == "verified.8")
            self.assertEqual("API 29" in report, status == "blocked.api")

    def test_speech_launcher_requires_its_own_result_before_reporting_success(self):
        argv = ["instrument", "--device", "synthetic", "--run", self.run_id]
        for status, exit_code in [
            ("passed", 0), ("blocked.local", 2), ("focus.v1", 1),
            ("verified.8", 1), ("blocked.api", 1), ("unexpected", 1),
        ]:
            output = io.StringIO()
            with contextlib.ExitStack() as stack:
                stack.enter_context(contextlib.redirect_stdout(output))
                stack.enter_context(patch("sys.argv", argv))
                stack.enter_context(patch.object(probe, "device"))
                stack.enter_context(patch.object(probe, "scope"))
                stack.enter_context(patch.object(probe, "exercise", return_value=status))
                self.assertEqual(probe.main(), exit_code)
            self.assertEqual("Verified private" in output.getvalue(), exit_code != 1)
            self.assertEqual("Verified file-only" in output.getvalue(), exit_code == 0)

    def test_documents_reuse_signed_preflight_and_clean_up_on_timeout_or_old_runner(self):
        for mode in ("ok", "stale", "timeout"):
            calls = []

            def adb(*args, payload=None, **options):
                calls.append(args)
                if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE):
                    self.assertIn("cache/speech-" + self.run_id + ".json", args[-1])
                    self.assertRegex(payload, rb"^documents:[a-f0-9]{64}\n\Z")
                    if len(calls) == 1:
                        self.ticket = payload
                        self.proof = hashlib.sha256(payload[:-1]).hexdigest()
                    else:
                        self.assertEqual(self.ticket, payload)
                        self.assertIn("unlink cache/speech-", args[-1])
                    return b""
                self.assertEqual(args, ("shell", "am", "instrument", "--user", "0", "-w", probe.COMPONENT))
                self.assertLessEqual(options["timeout"], 60)
                if mode == "timeout":
                    raise TimeoutError()
                if mode == "stale":
                    return self.result()
                return (f"INSTRUMENTATION_RESULT: documents={self.run_id}:{self.proof}:verified.8\n"
                        "INSTRUMENTATION_CODE: -1\n").encode()

            with patch.object(probe, "preflight") as preflight:
                if mode == "ok":
                    self.assertEqual(probe.exercise(adb, self.run_id, documents=True), "verified.8")
                else:
                    with self.assertRaises(TimeoutError if mode == "timeout" else probe.Refused):
                        probe.exercise(adb, self.run_id, documents=True)
                preflight.assert_called_once_with(adb, "speech", self.run_id)
            self.assertEqual(len(calls), 3)
            self.assertNotIn(self.ticket.decode().strip(), repr(calls))
            self.assertNotIn(self.proof, repr(calls))

    def controls_result(self, status="focus.v1"):
        return (f"INSTRUMENTATION_RESULT: controls={self.run_id}:{self.proof}:{status}\n"
                "INSTRUMENTATION_CODE: -1\n").encode()

    def test_controls_receipt_is_distinct_from_synthesis_and_documents(self):
        self.proof = "0"*64
        valid = self.controls_result()
        self.assertEqual(probe.outcome(valid, self.run_id, self.proof, controls=True), "focus.v1")
        for options in ({}, {"documents": True}, {"controls": True, "documents": True}):
            with self.assertRaises(probe.Refused):
                probe.outcome(valid, self.run_id, self.proof, **options)
        for bad in (self.result(), self.result("blocked.service"), self.controls_result("passed"),
                    valid.replace(b"controls=", b"documents=").replace(b"focus.v1", b"verified.8"),
                    valid + valid, valid.replace(b"0"*64, b"1"*64), valid.replace(b"a"*32, b"b"*32),
                    valid.replace(b"-1", b"0"), valid + b"x"*16385):
            with self.assertRaises(probe.Refused):
                probe.outcome(bad, self.run_id, self.proof, controls=True)

    def test_controls_ticket_never_requests_speech_and_is_cleaned_on_failure(self):
        for mode in ("ok", "stale", "timeout"):
            calls = []

            def adb(*args, payload=None, **options):
                calls.append(args)
                if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE):
                    self.assertRegex(payload, rb"^controls:[0-9a-f]{64}\n\Z")
                    self.assertEqual(len(payload), 74)
                    if len(calls) == 1:
                        self.ticket = payload
                        self.proof = hashlib.sha256(payload[:-1]).hexdigest()
                    else:
                        self.assertEqual(payload, self.ticket)
                        self.assertIn("unlink cache/speech-", args[-1])
                    return b""
                self.assertEqual(args, ("shell", "am", "instrument", "--user", "0", "-w", probe.COMPONENT))
                self.assertLessEqual(options["timeout"], 60)
                if mode == "timeout":
                    raise TimeoutError()
                return self.result() if mode == "stale" else self.controls_result()

            with patch.object(probe, "preflight") as preflight:
                with self.assertRaises(probe.Refused):
                    probe.exercise(adb, self.run_id, controls=True, documents=True)
                preflight.assert_not_called()
                if mode == "ok":
                    self.assertEqual(probe.exercise(adb, self.run_id, controls=True), "focus.v1")
                else:
                    with self.assertRaises(TimeoutError if mode == "timeout" else probe.Refused):
                        probe.exercise(adb, self.run_id, controls=True)
                preflight.assert_called_once_with(adb, "speech", self.run_id)
            self.assertEqual(len(calls), 3)
            self.assertNotIn(self.ticket.decode().strip(), repr(calls))
            self.assertNotIn(self.proof, repr(calls))

    def test_controls_mode_is_exclusive_and_reports_simulation(self):
        argv = ["instrument", "--device", "synthetic", "--run", self.run_id, "--controls"]
        with patch("sys.argv", argv + ["--documents"]), patch.object(probe, "device") as device, \
                contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            probe.main()
        device.assert_not_called()
        for status, exit_code in [(None, 0), ("focus.v1", 0), ("passed", 1), (probe.Refused(), 1)]:
            output = io.StringIO()
            args = argv + (["--preflight"] if status is None else [])
            with contextlib.ExitStack() as stack:
                stack.enter_context(contextlib.redirect_stdout(output))
                stack.enter_context(patch("sys.argv", args))
                adb = stack.enter_context(patch.object(probe, "device")).return_value
                scope = stack.enter_context(patch.object(probe, "scope"))
                preflight = stack.enter_context(patch.object(probe, "preflight"))
                exercise = stack.enter_context(patch.object(probe, "exercise", side_effect=[status]))
                self.assertEqual(probe.main(), exit_code)
                scope.assert_called_once_with("speech")
                if status is None:
                    preflight.assert_called_once_with(adb, "speech")
                    exercise.assert_not_called()
                else:
                    exercise.assert_called_once_with(adb, self.run_id, controls=True)
            self.assertNotIn(self.run_id, output.getvalue())
            self.assertEqual("simulated" in output.getvalue(), status == "focus.v1")
            self.assertNotIn("Verified file-only", output.getvalue())


if __name__ == "__main__":
    unittest.main()
