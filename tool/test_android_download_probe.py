"""Synthetic tests only. Never invoke adb from this module."""
import base64
import contextlib
import io
import json
import unittest
from unittest.mock import patch

import android_download_probe as probe


class AndroidDownloadProbeTest(unittest.TestCase):
    def setUp(self):
        self.adb_guard = patch.object(probe.subprocess, "run", side_effect=AssertionError("device"))
        self.adb_guard.start()
        self.addCleanup(self.adb_guard.stop)

    def test_only_the_active_ticket_can_authorize_each_launch(self):
        ticket = probe.Ticket("seed")
        other = probe.Ticket("recover", 81)
        self.assertNotEqual(ticket.receipt, other.receipt)
        def done(t, pid, count, phase=None):
            return f"{t.receipt}:{phase or t.phase}:{pid}:{count}\n".encode()

        for response in (b"", done(ticket, 0, 80), done(ticket, -1, 80),
                         done(ticket, 456, 0), done(ticket, 456, 31),
                         done(ticket, 456, 96), done(other, 456, 80),
                         done(ticket, 456, 80, "recover"), done(ticket, 456, 80) + b"x"):
            with self.assertRaises(probe.Refused):
                ticket.accept(response)
        self.assertIsNone(ticket.pid)
        ticket.accept(done(ticket, 456, 81))
        self.assertEqual((ticket.pid, ticket.remaining), (456, 81))
        with self.assertRaises(probe.Refused):
            ticket.accept(done(ticket, 456, 81))
        with self.assertRaises(probe.Refused):
            other.accept(done(other, 457, 82))
        other.accept(done(other, 457, 1))
        self.assertEqual(other.remaining, 1)

    def test_failed_phase_is_authenticated_and_bounded_to_known_stages(self):
        ticket = probe.Ticket("seed")
        for raw in (b"foreign:seed:failure:checkpoint\n",
                    f"{ticket.receipt}:seed:failure:private-session\n".encode()):
            with self.assertRaises(probe.Refused):
                ticket.accept(raw)
        self.assertIsNone(ticket.failure)
        raw = f"{ticket.receipt}:seed:failure:checkpoint\n".encode()
        ticket.accept(raw)
        self.assertEqual(ticket.failure, "checkpoint")
        self.assertIsNone(ticket.pid)
        with self.assertRaises(probe.Refused):
            ticket.accept(raw)

    def test_reopen_diagnostics_keep_the_phase_and_receipt_binding(self):
        for stage in ("reopenQueue", "reopenMissing", "reopenBound", "reopenChapters",
                      "reopenPoll", "reopenPartial", "reopenIdle"):
            ticket = probe.Ticket("recover", 72)
            for phase, proof in (("seed", ticket.receipt), ("recover", "foreign")):
                with self.assertRaises(probe.Refused):
                    ticket.accept(f"{proof}:{phase}:failure:{stage}\n".encode())
            ticket.accept(f"{ticket.receipt}:recover:failure:{stage}\n".encode())
            self.assertEqual(ticket.failure, stage)
            self.assertIsNone(ticket.pid)

    def test_windows_adb_reply_only_accepts_one_terminal_crlf(self):
        run = "e" * 32
        item = probe.Ticket("seed")
        proof = f"{item.receipt}:seed:456:94".encode()
        calls = []

        def adb(*args, **kw):
            calls.append(args)
            return proof + b"\r\n"

        clean = probe.await_reply(adb, run, item)
        self.assertEqual((item.pid, item.remaining), (456, 94))
        clean()
        self.assertIn(probe.hashlib.sha256(proof + b"\n").hexdigest(), calls[-1][-1])
        for bad in (b"\r\r\n", b"\n\n", b" \n", b"\r\nextra"):
            item = probe.Ticket("seed")
            data = f"{item.receipt}:seed:456:94".encode() + bad
            with self.assertRaises(probe.Refused):
                probe.await_reply(lambda *args, **kw: data, run, item)

    def test_interrupted_finish_is_distinct_from_a_restart_checkpoint(self):
        item = probe.Ticket("finish")
        with self.assertRaises(probe.Refused):
            item.accept(f"{item.receipt}:recover:456:0\n".encode())
        item.accept(f"{item.receipt}:finish:456:0\n".encode())
        self.assertEqual((item.pid, item.remaining), (456, 0))
        with self.assertRaises(probe.Refused):
            probe.Ticket("recover").accept(f"{item.receipt}:finish:456:0\n".encode())

    def test_idle_phones_refuse_before_a_job_or_fixture_can_be_created(self):
        for deep, light in ((b"IDLE", b"OVERRIDE"), (b"ACTIVE", b"IDLE"),
                            (b"IDLE_MAINTENANCE", b"OVERRIDE")):
            def adb(*args, **kwargs):
                self.assertEqual(args[:4], ("shell", "cmd", "deviceidle", "get"))
                return deep if args[4] == "deep" else light
            with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(probe.Refused):
                probe.require_scheduling_window(adb)
            self.assertIn("idle", out.getvalue())
        probe.require_scheduling_window(lambda *args: b"ACTIVE\r\n")

    def test_private_transfer_is_exclusive_bounded_and_uses_stdin(self):
        calls = []
        def adb(*args, payload=None, **kw):
            calls.append((args, payload))
            return b""
        fixture = b"\0asm\x01\0\0\0\x1a\xff\r\n" * 100
        run = "e" * 32
        ticket = probe.Ticket("seed")
        with probe.fixture_file(adb, run, fixture):
            probe.deliver(adb, run, probe.hashlib.sha256(fixture).hexdigest(), ticket)
        self.assertEqual(len(calls), 3)
        (put, raw), (issue, private), (release, _) = calls
        self.assertEqual(base64.b64decode(raw, validate=True), fixture)
        self.assertNotIn(b"\x1a", raw)
        self.assertIn("base64 -d", put[-1])
        self.assertIn("set -euC", put[-1])
        self.assertIn("! -L cache", put[-1])
        self.assertIn("! -e cache/download-", put[-1])
        self.assertIn("sha256sum", release[-1])
        self.assertIn("unlink cache/download-" + run + ".wasm", release[-1])
        self.assertEqual(json.loads(private)["receipt"], ticket.receipt)
        for args, _ in calls:
            self.assertEqual(args[:4], ("shell", "-T", "run-as", probe.PACKAGE))
            self.assertNotIn(ticket.receipt, repr(args))
        for bad in (b"", b"x" * (probe.MAX_WASM + 1)):
            with self.assertRaises(probe.Refused):
                with probe.fixture_file(adb, run, bad):
                    self.fail("unbounded fixture")
        self.assertEqual(len(calls), 3)

    def test_mismatched_response_never_stops_the_process_or_deletes_the_reply(self):
        calls = []
        def adb(*args, **kw):
            calls.append(args)
            if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE) and "wc -l" in args[-1]:
                return (b"0" * 32) + b":seed:416:80\n"
            return b""
        with patch.object(probe, "preflight", return_value={"identity": {"owner": "d" * 32}}), \
                patch.object(probe, "checkpoint") as save:
            with self.assertRaises(probe.Refused):
                probe.exercise(adb, "d" * 32, b"synthetic wasm")
        save.assert_not_called()
        self.assertFalse(any("force-stop" in args for args in calls))
        self.assertFalse(any("unlink" in args[-1] and ".reply" in args[-1] for args in calls))

    def test_before_connection_only_reports_verified_test_startup_stages(self):
        run = "e" * 32
        actions = []

        def fake(*args, **kw):
            actions.append(args)
            if "pidof" in args:
                self.assertEqual(args[-1], probe.PACKAGE)
                return b"123\n"
            self.assertIn("--pid=123", args[-1])
            self.assertIn(run, args[-1])
            return b"ticket\n"

        self.assertEqual(probe.boot_stage(fake, run), "ticket")
        self.assertEqual(len(actions), 2)
        with self.assertRaises(probe.Refused):
            probe.boot_stage(fake, "x;bad")

        def contaminated(*args, **kw):
            return b"123\n" if "pidof" in args else b"ticket\nnot-safe"

        self.assertEqual(probe.boot_stage(contaminated, run), "unknown")
        for stage in ("failed", "ticket", "connected"):
            def reported(*args, **kw):
                return b"123\n" if "pidof" in args else stage.encode()
            self.assertEqual(probe.boot_stage(reported, run), stage)

    def test_unowned_profiles_invalid_run_ids_and_pid_reuse_stop(self):
        def foreign(*args, **_):
            return b"foreign\n"

        with self.assertRaises(probe.Refused):
            probe.preflight(foreign, "download", "e"*32)
        for run in ("", "b"*31, "../escape", "A"*32):
            with self.assertRaises(probe.Refused):
                probe.deliver(foreign, run, "a"*64, probe.Ticket("seed"))
        with self.assertRaises(probe.Refused):
            probe.verify_process(lambda *_: b"42\n", 42, previous=42)
        with self.assertRaises(probe.Refused):
            probe.verify_process(lambda *_: b"456\n", 42)

    def test_only_the_owner_user_can_run_the_probe(self):
        def other(*args):
            self.assertEqual(args, ("shell", "am", "get-current-user"))
            return b"10\n"

        with self.assertRaises(probe.Refused):
            probe.preflight(other, "download")

    def test_expired_ticket_cleanup_checks_content_and_ownership(self):
        calls = []

        def adb(*args, payload=None):
            calls.append((args, payload))

        item = probe.Ticket("seed")
        clean = probe.deliver(adb, "c"*32, "a"*64, item)
        clean()
        self.assertEqual(len(calls), 2)
        (_, issued), (args, check) = calls
        self.assertEqual(check, issued)
        self.assertNotIn(item.receipt, repr(args))
        self.assertIn('= "$issued"', args[-1])
        self.assertIn("unlink cache/download-" + "c"*32 + ".json", args[-1])
        self.assertNotIn("rm ", args[-1])

    def test_secondary_launch_rechecks_the_exact_private_owner(self):
        def stale(*args):
            if args[:2] == ("shell", "am"):
                return b"0\n"
            self.assertEqual(args[:4], ("shell", "-T", "run-as", probe.PACKAGE))
            self.assertIn("active:" + "d"*32, args[-1])
            return b"fresh\n"

        with patch("android_probe_host._trusted", return_value={"identity": {"owner": "d"*32}}):
            with self.assertRaises(probe.Refused):
                probe.check_recovery(stale, "d"*32)

    def test_mocked_two_process_handoff_never_stops_before_an_authenticated_reply(self):
        records, calls = [], []
        fixture = b"synthetic wasm"
        def adb(*args, payload=None, **_):
            calls.append(args)
            if args[:4] == ("shell", "-T", "run-as", probe.PACKAGE):
                if payload is None:
                    if "active:" in args[-1]:
                        self.assertEqual(len(records), 1)
                        return b"active\n"
                    if "wc -l" in args[-1]:
                        ticket = records[-1]
                        self.assertEqual(calls[-2][0:3], ("shell", "am", "start"))
                        return (f"{ticket['receipt']}:{ticket['phase']}:"
                                f"{415 + len(records)}:{90 - len(records)}\n").encode()
                    if "unlink " in args[-1]:
                        return b""
                    return b"fresh\n"
                if "cat >" in args[-1] and ".json" in args[-1]:
                    records.append(json.loads(payload))
                return b""
            if args == ("shell", "am", "start", "--user", "0", "-n", probe.ACTIVITY):
                return b""
            if args == ("shell", "pidof", probe.PACKAGE):
                return str(415 + len(records)).encode()
            if args == ("shell", "am", "force-stop", "--user", "0", probe.PACKAGE):
                self.assertEqual(calls[-2], ("shell", "pidof", probe.PACKAGE))
                self.assertEqual(len(records), 1)
                return b""
            self.fail("unexpected command")

        out = io.StringIO()
        record = {"identity": {"owner": "c" * 32}}
        with contextlib.redirect_stdout(out), patch("android_probe_host._trusted", return_value=record), \
                patch.object(probe, "checkpoint") as save:
            probe.exercise(adb, "c"*32, fixture)
        save.assert_called_once_with(record, probe.hashlib.sha256(fixture).hexdigest(), 89)
        self.assertEqual([item["phase"] for item in records], ["seed", "recover"])
        self.assertEqual(records[1]["maximum"], 89)
        self.assertEqual(sum("force-stop" in args for args in calls), 1)
        self.assertFalse(any("reverse" in args for args in calls))
        for item in records:
            self.assertNotIn(item["receipt"], repr(calls) + out.getvalue())


if __name__ == "__main__":
    unittest.main()
