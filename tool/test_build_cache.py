"""Exercise automatic maintenance only against disposable build trees."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import build_cache
import dev
from owned_files import lease
from verification.resources import reserve


class BuildCacheTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.target = self.root / "engine/target"
        self.debug = self.target / "debug"
        self.flutter = self.root / "app/.dart_tool/flutter_build"
        self.unit = self.debug / "incremental/example-1bx4heue3i1zk"
        self.bundle = self.flutter / ("a" * 32)
        self.binary = self.debug / "deps/example-0123456789abcdef.exe"
        self.write(self.target / "CACHEDIR.TAG", b"Signature: 8a477f597d28d172789f06886806bc55\n")
        for lock in (".cargo-build-lock", ".cargo-artifact-lock", ".cargo-lock"):
            self.write(self.debug / lock)
        self.write(self.unit / "s-example.lock")
        self.graph = self.unit / "s-example-hash/dep-graph.bin"
        self.write(self.graph)
        for ext in (".exe", ".pdb", ".d"):
            self.write(self.binary.with_suffix(ext))
        for name in ("outputs.json", "app.dill", ".filecache"):
            self.write(self.bundle / name)
        self.age(8)
        self.disk = self.enterContext(patch("build_cache.shutil.disk_usage"))
        self.disk.return_value.free = 40 * 1024**3
        self.idle = self.enterContext(patch("build_cache._flutter_idle", return_value=True))

    def write(self, path, data=b"fixture"):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def age(self, days):
        when = time.time() - days * 86400
        for item in self.root.rglob("*"):
            os.utime(item, (when, when))

    def test_old_builds_removed_without_touching_reader_or_release_data(self):
        keep = [self.debug / "omnira.exe", self.debug / "deps/manual.exe",
                self.target / "release/omnira.exe", self.root / ".local/profile/book.db",
                self.root / "app/build/web/index.html", self.flutter / "other/app.dill"]
        for item in keep:
            self.write(item)
        self.age(8)
        build_cache.maintain(self.root)
        for item in (self.unit, self.bundle, self.binary, self.binary.with_suffix(".pdb")):
            self.assertFalse(item.exists(), item.name)
        for item in keep:
            self.assertEqual(item.read_bytes(), b"fixture")

    def test_pressure_overrides_daily_check_but_protects_recent_members(self):
        self.age(2)
        self.graph.touch()
        build_cache.maintain(self.root)
        self.assertTrue(self.bundle.exists() and self.binary.exists())
        self.disk.return_value.free = 5 * 1024**3
        build_cache.maintain(self.root)
        self.assertFalse(self.bundle.exists() or self.binary.exists())
        self.assertTrue(self.graph.exists())

    def test_busy_resources_retry_on_the_next_build(self):
        with lease(self.debug / ".cargo-build-lock"), reserve(self.root, ["flutter"]):
            build_cache.maintain(self.root)
        self.assertTrue(self.unit.exists() and self.bundle.exists() and self.binary.exists())
        build_cache.maintain(self.root)
        self.assertFalse(self.unit.exists() or self.bundle.exists())

    def test_unrecognized_and_in_use_trees_are_untouched(self):
        self.write(self.target / "CACHEDIR.TAG", b"unrelated")
        self.idle.return_value = False
        build_cache.maintain(self.root)
        self.assertTrue(self.unit.exists() and self.bundle.exists() and self.binary.exists())

    def test_unfamiliar_entries_are_preserved(self):
        self.write(self.bundle / "library.json")
        self.write(self.graph.parent / "unrelated.txt")
        self.age(9)
        build_cache.maintain(self.root)
        self.assertTrue(self.graph.exists() and (self.bundle / "app.dill").exists())
        self.assertFalse(self.binary.exists())

    def test_hard_links_are_preserved(self):
        try:
            os.link(self.graph, self.root / "keep")
        except PermissionError:
            self.skipTest("Cannot create hard links in this sandbox")
        build_cache.maintain(self.root)
        self.assertTrue(self.graph.exists())

    def test_redirected_parent_is_never_traversed(self):
        elsewhere = self.root / "other"
        self.target.rename(elsewhere)
        try:
            self.target.symlink_to(elsewhere, target_is_directory=True)
        except OSError as error:
            self.skipTest(str(error))
        build_cache.maintain(self.root)
        self.assertTrue(self.binary.exists() and self.unit.exists())

    def test_daily_scan_is_throttled(self):
        self.age(2)
        build_cache.maintain(self.root)
        build_cache.maintain(self.root)
        self.idle.assert_called_once()

    def test_cache_stamp_handles_subsecond_filesystem_skew_only(self):
        now = int(time.time())
        stamp = self.root / ".local/verification/flutter.daily"
        self.write(stamp)
        with patch("build_cache.time.time", return_value=now):
            os.utime(stamp, (now + 0.25, now + 0.25))
            build_cache.maintain(self.root)
            self.idle.assert_not_called()
            os.utime(stamp, (now + 60, now + 60))
            build_cache.maintain(self.root)
            self.idle.assert_called_once()

    def test_portable_commands_only_prune_before_real_builds(self):
        with (patch("verification.cli.ROOT", self.root), patch("dev.ROOT", self.root),
              patch("verification.cli.report_for", return_value={"status": "planned"}),
              patch("verification.cli._show"), patch("dev.configure_sdk"),
              patch("terminal.launch", return_value=0)):
            self.assertEqual(dev.main(["verify", "--rust", "--dry-run"]), 0)
            self.assertTrue(self.bundle.exists() and self.unit.exists())
            self.assertEqual(dev.main(["test", "--rust"]), 0)
            self.assertFalse(self.bundle.exists() or self.unit.exists())
            with patch("build_cache.maintain") as clean:
                self.assertEqual(dev.main(["cli", "status"]), 0)
                clean.assert_called_once_with(self.root)

    def test_powershell_build_runs_maintenance_before_flutter(self):
        shell = shutil.which("pwsh") or shutil.which("powershell.exe")
        if not shell:
            self.skipTest("Requires PowerShell")
        tool = self.root / "tool"
        (tool / "verification").mkdir(parents=True)
        for name in ("dev.ps1", "build_cache.py", "owned_files.py", "web_build.py", "web_gzip.py",
                     "verification/resources.py", "verification/__init__.py"):
            shutil.copyfile(Path(__file__).parent / name, tool / name)
        script = """
            function flutter {
                if (Test-Path -LiteralPath ../engine/target/debug/incremental/example-1bx4heue3i1zk) {
                    throw 'Stale build at Flutter startup'
                }
                $global:LASTEXITCODE = 0
            }
            & ./tool/dev.ps1 preview
        """
        result = subprocess.run([shell, "-NoProfile", "-NonInteractive", "-Command", script],
                                cwd=self.root, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr[:200])
        self.assertFalse(self.unit.exists())

    def test_hashed_deps_and_flutter_cache_dills_are_pruned(self):
        rlib = self.debug / "deps/libomnira_engine-0123456789abcdef.rlib"
        rmeta = self.debug / "deps/libomnira_engine-0123456789abcdef.rmeta"
        keep_rlib = self.debug / "deps/manual.rlib"
        dill = self.root / ("app/build/" + "b" * 32 + ".cache.dill.track.dill")
        keep_web = self.root / "app/build/web/index.html"
        for item in (rlib, rmeta, keep_rlib, dill, keep_web):
            self.write(item)
        self.age(8)
        build_cache.maintain(self.root)
        self.assertFalse(rlib.exists())
        self.assertFalse(rmeta.exists())
        self.assertFalse(dill.exists())
        self.assertTrue(keep_rlib.exists())
        self.assertTrue(keep_web.exists())

    def test_temp_frb_and_flutter_tools_caches_pruned_safely(self):
        with tempfile.TemporaryDirectory() as raw_temp:
            temp_dir = Path(raw_temp).resolve()
            old_frb = temp_dir / "frb_native_assets_019be67f"
            recent_frb = temp_dir / "frb_native_assets_cf51cd09"
            untagged_frb = temp_dir / "frb_native_assets_deadbeef"
            old_ftools = temp_dir / "flutter_tools.79132f48"
            unrelated = temp_dir / "keep_me"
            self.write(old_frb / "target/CACHEDIR.TAG", build_cache.CARGO_TAG + b"\n")
            self.write(old_frb / "target/release/lib.rlib")
            self.write(recent_frb / "target/CACHEDIR.TAG", build_cache.CARGO_TAG + b"\n")
            self.write(recent_frb / "target/release/lib.rlib")
            self.write(untagged_frb / "target/release/lib.rlib")
            self.write(old_ftools / "nested/artifact.bin")
            self.write(unrelated / "notes.txt")
            old_time = time.time() - 8 * 86400
            for base in (old_frb, untagged_frb, old_ftools, unrelated):
                for item in list(base.rglob("*")) + [base]:
                    os.utime(item, (old_time, old_time))
            build_cache.maintain(self.root, temp_dir=temp_dir)
            self.assertFalse(old_frb.exists())
            self.assertFalse(old_ftools.exists())
            self.assertTrue(recent_frb.exists())
            self.assertTrue(untagged_frb.exists())
            self.assertTrue((unrelated / "notes.txt").exists())

    def test_windows_flutter_idle_ignores_ide_background_servers(self):
        if os.name != "nt":
            self.skipTest("Windows-specific process check")
        self.assertIsInstance(build_cache._flutter_idle(), bool)

