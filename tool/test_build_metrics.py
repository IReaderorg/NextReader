"""Build measurements never need a user profile or a real project build here."""
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import build_metrics as metrics


class BuildMetricsTest(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / "engine").mkdir()

    def report(self, *args, status=0):
        stream = io.StringIO()
        with redirect_stdout(stream):
            self.assertEqual(metrics.main(["--json", *args], root=self.root), status)
        text = stream.getvalue()
        self.assertNotIn("sensitive", text)
        self.assertNotIn(str(self.root), text)
        self.assertNotIn(self.root.name, text)
        return json.loads(text)

    def test_isolated_cold_then_warm_counts_artifacts_and_cleans_only_its_cache(self):
        sibling = self.root / ".local" / "existing"
        sibling.mkdir(parents=True)
        other = sibling / "preserve"
        other.write_bytes(b"untouched")
        targets = []

        def build(args, *, cwd, env, **kwargs):
            self.assertEqual(cwd, self.root / "engine")
            self.assertIn("--locked", args)
            self.assertIn("--offline", args)
            self.assertIn("--lib", args)
            self.assertEqual(env["CARGO_PROFILE_DEV_DEBUG"], "0")
            target = Path(env["CARGO_TARGET_DIR"])
            self.assertTrue(target.parent.samefile(sibling.parent))
            self.assertTrue(target.is_dir())
            targets.append(target)
            artifact = target / "sensitive.dll"
            fresh = artifact.exists()
            artifact.write_bytes(b"binary")
            messages = [
                {"reason": "compiler-artifact", "fresh": True,
                 "target": {"name": "dependency"}, "filenames": []},
                {"reason": "compiler-artifact", "fresh": fresh,
                 "target": {"name": "nextreader_engine"}, "filenames": [str(artifact)]},
                {"reason": "compiler-message", "message": "sensitive"},
                {"reason": "build-finished", "success": True},
            ]
            return subprocess.CompletedProcess(args, 0, "\n".join(map(json.dumps, messages)), "")

        with patch.object(metrics.subprocess, "run", side_effect=build):
            report = self.report("rust", "--cold", "--repeat", "2", "--no-debug-info")
        first, second = report["samples"]
        self.assertEqual((first["compiled"], first["fresh"]), (1, 1))
        self.assertEqual((second["compiled"], second["fresh"]), (0, 2))
        self.assertEqual(first["outputs"], {".dll": 6})
        self.assertGreaterEqual(first["elapsedMs"], 0)
        self.assertEqual(targets[0], targets[1])
        self.assertFalse(targets[0].exists())
        self.assertEqual(other.read_bytes(), b"untouched")

    def test_does_not_expose_build_errors_or_reuse_failed_cold_cache(self):
        failed = subprocess.CompletedProcess([], 101, "sensitive content", "sensitive path")
        with patch.object(metrics.subprocess, "run", return_value=failed) as run:
            report = self.report("rust", "--cold", "--repeat", "2", status=1)
        self.assertEqual(report["error"], "cargo.failed")
        self.assertEqual(run.call_count, 1)
        self.assertFalse(any((self.root / ".local").iterdir()))

    def test_interruption_reports_a_distinct_status_and_releases_the_target(self):
        with patch.object(metrics.subprocess, "run", side_effect=KeyboardInterrupt):
            report = self.report("rust", "--cold", status=130)
        self.assertEqual(report["error"], "interrupted")
        self.assertFalse(any((self.root / ".local").iterdir()))

    def test_redirected_cold_cache_cannot_receive_any_build_data(self):
        other = self.root / "other"
        other.mkdir()
        try:
            (self.root / ".local").symlink_to(other, target_is_directory=True)
        except OSError as error:
            if getattr(error, "winerror", None) == 1314:
                self.skipTest("Test account cannot create directory links")
            raise
        with patch.object(metrics.subprocess, "run") as run:
            report = self.report("rust", "--cold", status=1)
        self.assertEqual(report["error"], "cache.invalid")
        run.assert_not_called()
        self.assertFalse(any(other.iterdir()))

    def test_a_partial_report_cannot_be_mistaken_for_a_successful_build(self):
        data = subprocess.CompletedProcess([], 0, '{"reason":"build-finished","success":true}', "")
        with patch.object(metrics.subprocess, "run", return_value=data):
            report = self.report("rust", status=1)
        self.assertEqual(report["error"], "cargo.output")

    def test_dependency_versions_are_distinct_from_repeated_tree_edges(self):
        tree = """nextreader_engine v0.1.0 (sensitive path)
serde v1.0.0
derive-me v1.0.0 (proc-macro)
serde v1.0.0 (*)
serde v2.0.0
"""
        data = subprocess.CompletedProcess([], 0, tree, "")
        with patch.object(metrics.subprocess, "run", return_value=data):
            report = self.report("dependencies")
        self.assertEqual(report["packages"], 4)
        self.assertEqual(report["duplicates"], {"serde": ["1.0.0", "2.0.0"]})
        self.assertEqual(report["procMacros"], ["derive-me"])

    def test_sizes_are_in_input_order_and_never_report_filenames(self):
        first = self.root / "sensitive.exe"
        second = self.root / "sensitive.wasm"
        first.write_bytes(b"x" * 50_000)
        second.write_bytes(b"two")
        result = self.report("sizes", "--gzip", str(first), str(second))
        self.assertEqual([row["bytes"] for row in result["files"]], [50_000, 3])
        self.assertLess(result["files"][0]["gzipBytes"], 500)
        self.assertEqual(result["totalBytes"], 50_003)
        self.assertEqual(self.report("sizes", str(self.root), status=1)["error"], "file.invalid")


if __name__ == "__main__":
    unittest.main()
