"""Inputs and outputs both have to match before reusing a Flutter web build."""
import contextlib
import io
import json
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from web_build import Artifacts, Busy, BuildError, main


class WebBuild(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / "app"
        for path in [
            "pubspec.yaml", "pubspec.lock", "lib/main.dart", "web/index.html",
            "packages/local/lib/control.dart", "assets/l10n/en.json", "hook/build.dart",
        ]:
            self.write(path, "fixture")
        self.config("3.50.3")
        self.built = 0
        self.cache = Artifacts(self.root)

    def write(self, name, data):
        file = self.app / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data, encoding="utf-8")
        return file

    def config(self, version):
        self.write(".dart_tool/package_config.json", json.dumps({
            "flutterVersion": version,
            "generatorVersion": "3.14.3",
            "packages": [{"rootUri": "../"}, {"rootUri": "../packages/local"}],
        }))

    def compile(self):
        self.built += 1
        self.write("build/web/index.html", "reader")
        self.write("build/web/main.dart.js", "script")
        self.write("build/web/assets/AssetManifest.bin", "asset")

    def test_launcher_reports_success_without_json(self):
        output = io.StringIO()
        with patch("web_build.Artifacts", return_value=self.cache), \
                patch("web_build.subprocess.run", side_effect=lambda *a, **k: self.compile()), \
                contextlib.redirect_stdout(output):
            self.assertEqual(main(["ensure"]), 0)
            self.assertEqual(main(["ensure"]), 0)
        self.assertIn("built", output.getvalue())
        self.assertIn("reused", output.getvalue())
        self.assertEqual(self.built, 1)

    def test_ordinary_builds_never_read_or_forward_local_community_defaults(self):
        defaults = self.cache.community_defaults()
        defaults.parent.mkdir(parents=True, exist_ok=True)
        defaults.write_text('{"example":"synthetic"}', encoding="utf-8")
        with patch("web_build.Artifacts", return_value=self.cache), \
                patch.object(self.cache, "community_defaults", side_effect=AssertionError("unexpected config access")), \
                patch("web_build.subprocess.run", side_effect=lambda *a, **k: self.compile()) as run, \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(main(["ensure"]), 0)
            self.assertFalse(any("--dart-define-from-file" in arg for arg in run.call_args.args[0]))
            defaults.write_text('{"example":"changed"}', encoding="utf-8")
            self.assertEqual(main(["check"]), 0)
            self.assertEqual(main(["ensure"]), 0)
            self.assertEqual(self.built, 1)

    def test_configured_web_build_keeps_json_output_separate(self):
        output = io.StringIO()
        defaults = self.cache.community_defaults()
        defaults.parent.mkdir(parents=True, exist_ok=True)
        defaults.write_text("{}", encoding="utf-8")
        with patch("web_build.Artifacts", side_effect=lambda **opts: Artifacts(self.root, **opts)), \
                patch("web_build.subprocess.run", side_effect=lambda *a, **k: self.compile()) as run, \
                contextlib.redirect_stdout(output):
            self.assertEqual(main(["ensure", "--community-defaults", "--json"]), 0)
        self.assertEqual(json.loads(output.getvalue())["action"], "built")
        self.assertIn("--dart-define-from-file=../.local/ireader-community.json", run.call_args.args[0])
        self.assertIs(run.call_args.kwargs["stdout"], sys.stderr)
        configured = Artifacts(self.root, community_defaults=True)
        self.assertTrue(configured.status()["reusable"])
        self.assertFalse(self.cache.status()["reusable"])
        defaults.write_text('{"example":"changed"}', encoding="utf-8")
        self.assertFalse(configured.status()["reusable"])
        self.assertEqual(self.cache.ensure(self.compile), "built")
        self.assertFalse(configured.status()["reusable"])

    def test_explicit_community_build_requires_its_input_before_compiling(self):
        configured = Artifacts(self.root, community_defaults=True)
        with self.assertRaisesRegex(BuildError, "local configuration"):
            configured.ensure(self.compile)
        self.assertEqual(self.built, 0)

    def test_prepares_verified_variants_without_changing_the_web_output(self):
        def compile_web():
            self.compile()
            self.write("build/web/main.dart.js", "const value = 'A';\n" * 2048)
            self.write("build/web/assets/book.js", "private" * 1024)

        self.assertEqual(self.cache.ensure(compile_web), "built")
        encoded = self.root / ".local/build/web-gzip/main.dart.js.nrgz"
        self.assertTrue(encoded.is_file())
        first = encoded.read_bytes()
        self.assertEqual(list(encoded.parent.iterdir()), [encoded])
        self.assertFalse(any(self.cache.output.rglob("*.nrgz")))
        self.assertTrue(self.cache.status()["reusable"])
        with patch("web_gzip.asset", side_effect=AssertionError("re-read hashed file")):
            self.assertEqual(self.cache.ensure(self.compile), "reused")
        self.assertEqual(encoded.read_bytes(), first)
        encoded.unlink()
        self.assertEqual(self.cache.ensure(self.compile), "reused")
        self.assertEqual(encoded.read_bytes(), first)
        self.assertEqual(self.built, 1)
        self.write("lib/main.dart", "changed")
        self.assertEqual(self.cache.ensure(lambda: self.write(
            "build/web/main.dart.js", "const value = 'B';\n" * 2048)), "built")
        self.assertNotEqual(encoded.read_bytes(), first)

    def test_unknown_variant_never_blocks_an_ordinary_build_or_gets_replaced(self):
        foreign = self.root / ".local/build/web-gzip/main.dart.js.nrgz"
        foreign.parent.mkdir(parents=True)
        foreign.write_bytes(b"foreign")

        def compile_web():
            self.compile()
            self.write("build/web/main.dart.js", "a" * 4096)

        self.assertEqual(self.cache.ensure(compile_web), "built")
        self.assertEqual(foreign.read_bytes(), b"foreign")
        self.assertTrue(self.cache.status()["reusable"])

    def test_hit_and_invalidation(self):
        self.assertFalse(self.cache.status()["reusable"])
        self.assertFalse((self.root / ".local").exists())
        self.assertEqual(self.cache.ensure(self.compile), "built")
        self.assertEqual(self.cache.ensure(self.compile), "reused")
        self.assertEqual(self.built, 1)
        for name in [
            "lib/main.dart", "pubspec.lock", "assets/logo.png", "assets/l10n/en.json",
            "web/index.html", "hook/build.dart", "packages/local/lib/control.dart",
            "build/web/main.dart.js", "build/web/assets/AssetManifest.bin",
        ]:
            self.write(name, "changed")
            self.assertFalse(self.cache.status()["reusable"], name)
            self.assertEqual(self.cache.ensure(self.compile), "built")
        self.config("4")
        self.assertFalse(self.cache.status()["reusable"])
        self.cache.ensure(self.compile)
        self.assertTrue(self.cache.status()["reusable"])
        (self.app / "lib/main.dart").unlink()
        self.assertFalse(self.cache.status()["reusable"])

    def test_busy_or_failed_build_never_reuses_artifact(self):
        with self.cache.lease():
            with self.assertRaises(Busy):
                self.cache.ensure(self.compile)
        self.cache.ensure(self.compile)
        self.write("lib/main.dart", "editing")
        with self.assertRaises(BuildError):
            self.cache.ensure(lambda: self.write("lib/main.dart", "edited during build"))
        self.assertFalse(self.cache.status()["reusable"])
        with self.assertRaises(OSError):
            self.cache.ensure(lambda: (_ for _ in ()).throw(OSError("failure")))
        self.assertFalse(self.cache.status()["reusable"])

    def test_foreign_stamp_and_unrelated_files_are_preserved(self):
        self.cache.ensure(self.compile)
        marker = self.cache.stamp
        self.assertNotIn(str(self.root), marker.read_text(encoding="utf-8"))
        self.cache.invalidate()
        self.assertFalse(marker.exists())
        self.assertTrue((self.app / "build/web/index.html").exists())
        marker.write_text("foreign", encoding="utf-8")
        with self.assertRaises(BuildError):
            self.cache.invalidate()
        self.assertEqual(marker.read_text(encoding="utf-8"), "foreign")

    def test_build_must_produce_expected_files_and_have_resolved_inputs(self):
        with self.assertRaises(BuildError):
            self.cache.ensure(lambda: None)
        self.cache.ensure(self.compile)
        (self.app / ".dart_tool/package_config.json").unlink()
        with self.assertRaises(BuildError):
            self.cache.ensure(self.compile)

    def test_content_changes_with_original_length_and_time(self):
        self.cache.ensure(self.compile)
        file = self.app / "lib/main.dart"
        meta = file.stat()
        file.write_text("changed", encoding="utf-8")
        os.utime(file, ns=(meta.st_atime_ns, meta.st_mtime_ns))
        self.assertFalse(self.cache.status()["reusable"])

    def test_unsupported_local_dependencies_cannot_match(self):
        self.write(".dart_tool/package_config.json", json.dumps({
            "flutterVersion": "3.50.3", "generatorVersion": "3.14.3",
            "packages": [{"rootUri": "../../external-project/"}],
        }))
        with self.assertRaises(BuildError):
            self.cache.ensure(self.compile)

    def test_symbolic_link_is_never_an_owned_record(self):
        self.cache.ensure(self.compile)
        marker = self.cache.stamp
        self.cache.invalidate()
        target = self.write("outside", "user")
        try:
            marker.symlink_to(target)
        except (NotImplementedError, OSError):
            self.skipTest("symlinks are unavailable")
        with self.assertRaises(BuildError):
            self.cache.invalidate()
        self.assertEqual(target.read_text(encoding="utf-8"), "user")


if __name__ == "__main__":
    unittest.main()
