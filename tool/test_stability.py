"""Safety properties of the opt-in stability exercise. No reader, profile or port required."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

import stability
from owned_files import directory
from stability_lab import CheckFailed, Lab, programs


class StabilityTests(unittest.TestCase):
    def setUp(self):
        base = directory(Path(__file__).resolve().parents[1], ".local", "stability")
        scope = tempfile.TemporaryDirectory(dir=base)
        self.addCleanup(scope.cleanup)
        self.root = Path(scope.name)

    def test_refuses_arbitrary_targets_data_and_unbounded_work(self):
        for args in (["--target", "../../private-target"], ["--data-dir", "restricted"],
                     ["--profile", "restricted"], ["--rounds", "0"], ["--jobs", "1"],
                     ["--rounds", "9", "--jobs", "16"], ["--reads", "17"],
                     ["--seconds", "0"], ["--seconds", "36000"]):
            with self.subTest(args=args), patch("subprocess.Popen") as spawn:
                output = io.StringIO()
                with redirect_stdout(output):
                    self.assertNotEqual(stability.main(args, root=self.root), 0)
                self.assertFalse(json.loads(output.getvalue())["ok"])
                self.assertNotIn("restricted", output.getvalue())
                spawn.assert_not_called()
        self.assertEqual(list(self.root.iterdir()), [])

    def test_rejects_missing_build_without_falling_back_to_path(self):
        with patch("subprocess.Popen") as spawn, self.assertRaises(CheckFailed):
            programs(self.root, "lab-target", False)
        spawn.assert_not_called()

    def test_deadline_and_storage_budget_block_the_next_operation(self):
        lab = Lab(self.root, (None, None), 10, {})
        with patch("stability_lab.shutil.disk_usage") as disk:
            disk.return_value.free = 1024
            with self.assertRaisesRegex(CheckFailed, "disk"):
                lab.budget()
        with patch("stability_lab.time.monotonic", return_value=lab.deadline + 1):
            with self.assertRaisesRegex(CheckFailed, "deadline"):
                lab.budget()

    def test_checkpoint_requires_the_original_task_and_one_completed_batch(self):
        task = {"id": "a" * 32, "done": 1, "total": 2, "status": "failed",
                "saved": False, "issue": "interrupted", "bookId": 1, "chapter": 2}
        queue = {"items": [task], "paused": False, "nextOffset": None}
        self.assertEqual(stability.checkpoint(queue, 2, "failed", task["id"]), task)
        for override in ({"done": 0}, {"done": 2}, {"saved": True}, {"chapter": 1},
                         {"status": "running"}, {"id": "b" * 32}):
            with self.subTest(override=override), self.assertRaises(CheckFailed):
                stability.checkpoint({**queue, "items": [{**task, **override}]},
                                     2, "failed", task["id"])
        with self.assertRaises(CheckFailed):
            stability.checkpoint({**queue, "items": [task, task]}, 2, "failed", task["id"])

    def test_child_environment_has_no_inherited_reader_or_proxy(self):
        with patch.dict("os.environ", {"HTTPS_PROXY": "unused", "NEXTREADER_BIND": "unused",
                                       "NEXTREADER_DATA_DIR": "ordinary"}):
            lab = Lab(self.root, (None, None), 10, {})
        self.assertNotIn("HTTPS_PROXY", lab.env)
        self.assertNotIn("NEXTREADER_BIND", lab.env)
        for key in ("NEXTREADER_DATA_DIR", "NEXTREADER_DEV_HOME", "USERPROFILE", "APPDATA",
                    "LOCALAPPDATA", "HOME", "XDG_DATA_HOME", "TEMP"):
            self.assertTrue(Path(lab.env[key]).is_relative_to(self.root))

    def test_oversized_output_is_rejected_before_decode(self):
        lab = Lab(self.root, (None, None), 10, {})
        for announcement, limit in ((False, 64 * 1024), (True, 128)):
            child = SimpleNamespace(stdout=io.BytesIO(b"x" * (limit + 10)))
            with self.assertRaisesRegex(CheckFailed, "output"):
                lab.output(child, announcement=announcement)
            self.assertEqual(child.stdout.tell(), limit + 1)

    def test_retry_cannot_silently_repeat_the_first_batch(self):
        def incoming(part, **extra):
            data = json.dumps(dict(q=[stability.fragment(3, part)], source="auto",
                                   target="fr", format="text", **extra)).encode()
            return SimpleNamespace(path="/translate", headers={"Content-Length": str(len(data))},
                                   server=SimpleNamespace(expected=(3, 2, None)),
                                   rfile=io.BytesIO(data))
        for request in [incoming(1), incoming(2, api_key="fixture")]:
            with self.assertRaisesRegex(CheckFailed, "providerSequence"):
                stability.Request.do_POST(request)

    def test_unknown_exception_details_never_reach_the_report(self):
        with patch("stability.programs", side_effect=OSError("private path and contents")):
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertNotEqual(stability.main([], root=self.root), 0)
        self.assertFalse(json.loads(output.getvalue())["ok"])
        self.assertNotIn("private", output.getvalue())


if __name__ == "__main__":
    unittest.main()
