"""CLI launcher and packaging stay headless and preserve argument boundaries."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import terminal


class Launcher(unittest.TestCase):
    def test_only_our_binary_is_used_and_cli_arguments_never_reach_cargo(self):
        with patch.object(terminal, "build", return_value=Path("binary")) as build, \
                patch.object(terminal.subprocess, "call", return_value=4) as child:
            self.assertEqual(4, terminal.launch(["cli", "--json", "config", "get", "two words"]))
            build.assert_called_once_with(release=False)
            child.assert_called_once_with([Path("binary"), "--json", "config", "get", "two words"])

    def test_benchmarks_use_release_and_all_by_default(self):
        with patch.object(terminal, "build", return_value=Path("bin")) as build, \
                patch.object(terminal.subprocess, "call", return_value=0) as child:
            terminal.launch(["benchmark", "--json"])
            build.assert_called_once_with(release=True)
            child.assert_called_once_with([Path("bin"), "benchmark", "all", "--json"])
            terminal.launch(["benchmark", "baseline", "compare", "--file", "before.json"])
            self.assertEqual(child.call_args.args[0][1:], ["benchmark", "baseline", "compare", "--file", "before.json"])

    def test_missing_tool_is_a_redacted_versioned_error(self):
        out = io.StringIO()
        with patch.object(terminal, "build", side_effect=OSError("secret-marker")), \
                contextlib.redirect_stdout(out):
            self.assertEqual(7, terminal.launch(["cli", "--json", "doctor"]))
        self.assertNotIn("secret-marker", out.getvalue())
        reply = json.loads(out.getvalue())
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "unavailable")

    def test_missing_binary_is_never_replaced_by_a_path_search(self):
        with tempfile.TemporaryDirectory() as home:
            self.assertRaises(OSError, terminal.executable, [b"{}", b"non-json"])
            root = Path(home)
            fake = root / "nextreader"
            fake.touch()
            event = {"reason": "compiler-artifact", "target": {"name": "other", "kind": ["bin"]},
                     "executable": str(fake)}
            self.assertRaises(OSError, terminal.executable, [json.dumps(event)])
            event["target"]["name"] = "nextreader"
            self.assertEqual(terminal.executable([json.dumps(event)]), fake)
