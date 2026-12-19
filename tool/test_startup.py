"""Exercise the headless timing probe without a persistent server."""
import tempfile
import unittest
from pathlib import Path

import measure_startup as startup


class StartupProbe(unittest.TestCase):
    def test_only_literal_ephemeral_loopback_ports(self):
        self.assertEqual(
            startup.assigned_port("NextReader server listening on http://127.0.0.1:38473\n"),
            38473,
        )
        for announcement in [
            "0", "65536", "3030/path", "11@else.invalid", "-123", "22?secret=1",
        ]:
            with self.assertRaises(ValueError):
                startup.assigned_port(
                    "NextReader server listening on http://127.0.0.1:" + announcement
                )
        with self.assertRaises(ValueError):
            startup.assigned_port("NextReader server listening on http://example.test:3890")

    def test_no_creation_next_to_missing_executable(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            with self.assertRaises(FileNotFoundError):
                startup.sample(folder / "missing.exe")
            self.assertEqual(list(folder.iterdir()), [])

    def test_only_an_empty_synthetic_library_counts(self):
        startup.require_empty({"ok": True, "result": []})
        for result in [{}, {"ok": True}, {"ok": False}, {"ok": True, "result": ["private"]}]:
            with self.assertRaisesRegex(ValueError, "synthetic") as error:
                startup.require_empty(result)
            self.assertNotIn("private", str(error.exception))


if __name__ == "__main__":
    unittest.main()
