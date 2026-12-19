"""Launcher contracts independent of an SDK or a connected device."""
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import unittest
from unittest.mock import Mock, patch

import playground


class Playground(unittest.TestCase):
    def preview(self, *args, expected=0):
        stream = io.StringIO()
        with redirect_stdout(stream), patch("playground.subprocess.run", side_effect=AssertionError):
            code = playground.main([*args, "--dry-run", "--json"])
        self.assertEqual(code, expected)
        self.assertNotIn("untrusted", stream.getvalue())
        return json.loads(stream.getvalue())

    def test_preview_uses_the_dedicated_entry_point_and_known_id(self):
        plan = self.preview("--story", "reader")
        self.assertEqual(plan["status"], "planned")
        self.assertEqual(plan["device"], "chrome")
        self.assertEqual(plan["story"], "reader")
        self.assertEqual(plan["target"], "playground/main.dart")
        self.assertEqual(self.preview("--device", "windows")["device"], "windows")
        with (patch("playground.shutil.which", return_value="flutter"),
              patch("playground.subprocess.run") as run):
            run.side_effect = lambda command, **_: Mock(returncode=17 if command[1] == "run" else 0)
            self.assertEqual(playground.main(["--story", "book-card"]), 17)
            call = run.call_args
            self.assertEqual(call.args[0], ["flutter", "run", "--no-pub", "-d", "chrome",
                                            "-t", "playground/main.dart", "--dart-define=NEXTREADER_STORY=book-card"])
            self.assertEqual(call.kwargs["cwd"], Path(playground.ROOT) / "app")

    def test_unknown_stories_devices_and_cli_passthrough_are_rejected(self):
        for args in (["--device", "untrusted"], ["--device", "android"],
                     ["--story", "untrusted"], ["--story", "reader&untrusted=true"],
                     ["--target", "untrusted"], ["--story", "../untrusted"]):
            self.assertEqual(self.preview(*args, expected=2)["status"], "error")

    def test_component_ids_have_one_syntax_and_one_owner(self):
        self.assertEqual(playground.components(
            "enum Story { book('book-card', Section.library), button('button', Section.ui); }"),
            {"library": ["book-card"], "ui": ["button"]})
        for body in ("", "book('a', Section.ui), book2('a', Section.ui)",
                     "bad('a&b', Section.ui)", "anything + dynamic"):
            with self.assertRaises(ValueError):
                playground.components("enum Story {" + body + ";}")


if __name__ == "__main__":
    unittest.main()
