"""Synthetic repositories only. No build, browser, emulator or active profile."""
from contextlib import redirect_stdout, redirect_stderr
import io
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from owned_files import lease
import workspaces


class Workspaces(unittest.TestCase):
    def setUp(self):
        project = tempfile.TemporaryDirectory()
        self.addCleanup(project.cleanup)
        self.root = Path(project.name).resolve()
        self.state = self.root / ".local/workspaces"
        subprocess.run(["git", "init", "--quiet"], cwd=self.root, check=True)
        (self.root / ".gitignore").write_text("/.local/\n", encoding="utf-8")
        for folder in ("engine/src/data", "app/lib/features", "tool"):
            (self.root / folder).mkdir(parents=True)
        replacement = patch.object(workspaces, "ROOT", self.root)
        replacement.start()
        self.addCleanup(replacement.stop)

    def call(self, *args, expected=0):
        output, error = io.StringIO(), io.StringIO()
        with redirect_stdout(output), redirect_stderr(error):
            status = workspaces.main([*args, "--json"])
        self.assertEqual(status, expected, output.getvalue())
        self.assertEqual(error.getvalue(), "")
        self.assertNotIn(str(self.root), output.getvalue())
        self.assertNotIn("sensitive-example", output.getvalue())
        return json.loads(output.getvalue())

    def create(self, name="downloads", scope="engine/src/data/downloads.rs",
               *options, expected=0):
        return self.call("create", "--name", name, "--feature", "downloads",
                         "--scope", scope, *options, expected=expected)

    def success_report(self, name):
        checks = self.call("verify", "--name", name, "--dry-run")["checks"]
        rows = [{"id": key, "status": "passed"} for key in checks]
        result = {"schemaVersion": 1, "status": "passed", "plans": [{"results": rows}],
                  "extra": "sensitive-example"}
        return "print(" + repr(json.dumps(result)) + ")\n"

    def test_preview_and_listing_are_read_only(self):
        self.assertEqual(self.call("status")["workspaces"], [])
        self.assertEqual(self.create("one", "engine/src/data", "--dry-run")["status"], "planned")
        self.assertFalse(self.state.exists())
        self.create()
        before = (self.state / "registry.json").read_bytes()
        plan = self.call("verify", "--name", "downloads", "--dry-run")
        self.assertEqual(plan["status"], "planned")
        self.assertIn("rust.test", plan["checks"])
        self.call("cleanup", "--name", "downloads", "--dry-run")
        self.assertEqual((self.state / "registry.json").read_bytes(), before)

    def test_distinct_scopes_and_case_insensitive_ancestor_conflicts(self):
        self.create("one", "app/lib/features/reader")
        self.create("two", "app/lib/features/reader_settings")
        for path in ("app/lib/features", "APP/lib/features/READER", "app/lib/features/reader/x.dart"):
            with self.subTest(path=path):
                result = self.create("third", path, expected=2)
                self.assertEqual(result["code"], "overlap")
        self.create("ONE", "engine/tests", expected=2)
        self.assertEqual([x["name"] for x in self.call("status")["workspaces"]], ["one", "two"])

    def test_schema_and_generated_contracts_are_exclusive_even_across_directories(self):
        self.create("schema", "engine/src/data/downloads.sql")
        self.create("other", "engine/src/data/reader.sql", expected=2)
        self.create("db", "engine/src/data/sqlite.rs", expected=2)
        self.create("contract", "engine/src/api.rs")
        self.create("http", "engine/server/src/rpc.rs", expected=2)
        self.create("models", "tool/gen_http_models.py", expected=2)
        self.create("adapter", "app/lib/bridge/native.dart", expected=2)
        self.create("independent", "engine/src/data/downloads.rs")
        for name, owner in (("contract", "bridge"), ("schema", "database")):
            result = self.call("verify", "--name", name, "--dry-run")
            self.assertIn(owner, result["features"])

    def test_windows_and_posix_scope_spellings_share_one_reservation(self):
        self.create("owner", r"engine\src\data\downloads.rs",
                    "--scope", "app/lib/features/downloads")
        self.create("file", "engine/src/data/downloads.rs", expected=2)
        self.create("folder", r"app\lib\features\downloads\child.dart", expected=2)

    def test_invalid_names_scopes_and_actions_have_no_side_effects(self):
        for name in ("..", "CON", "nul", "LPT5", "a" * 49, "bad/name", ".git", "a&b"):
            self.create(name, expected=2)
        for path in ("", ".", "../other", "engine/../other", "engine//src", "app/.git",
                     "/outside", "D:\\other", "app/android/key.properties", "app/test/*.dart",
                     ".local/x", "engine/target/bin", "unknown/sensitive-example",
                     "engine/src/frb_generated.rs", "app/lib/bridge/generated/wire.dart"):
            self.create("valid", path, expected=2)
        self.call("create", "--name", "unused", "--feature", "reader", expected=2)
        self.call("create", "--name", "unused", "--scope", "app/test", expected=2)
        self.call("status", "--device", expected=2)
        self.call("create", "--feature", "sensitive-example", expected=2)
        self.assertFalse(self.state.exists())

    def test_browser_and_device_are_advisory_exclusive_without_device_ids(self):
        self.create("browser", "app/lib/features/reader", "--browser")
        self.create("second", "app/test", "--browser", expected=2)
        self.create("phone", "engine/tests", "--device")
        self.create("second", "app/test", "--device", expected=2)
        self.call("cleanup", "--name", "phone", "--yes")
        self.create("second", "app/test", "--device")

    def test_ports_are_unique_and_occupied_port_is_preserved(self):
        one = self.create("one", "engine/src/data/downloads.rs", "--server")["workspace"]
        two = self.create("two", "app/lib/features/reader", "--server")["workspace"]
        self.assertNotEqual(one["port"], two["port"])
        with socket.socket() as busy:
            busy.bind(("127.0.0.1", one["port"]))
            report = self.call("status", "--name", "one")["workspaces"][0]
            self.assertTrue(report["portBusy"])
            self.call("cleanup", "--name", "one", "--yes", expected=2)
        self.call("cleanup", "--name", "one", "--yes")
        self.assertEqual(len(self.call("status")["workspaces"]), 1)

    def test_cleanup_refuses_uncommitted_work_and_foreign_state(self):
        self.create()
        self.call("cleanup", "--name", "downloads", expected=2)
        source = self.root / "engine/src/data/downloads.rs"
        source.write_text("pending", encoding="utf-8")
        self.assertTrue(self.call("status")["workspaces"][0]["dirty"])
        self.call("cleanup", "--name", "downloads", "--yes", expected=2)
        self.assertEqual(source.read_text(), "pending")
        source.unlink()
        (self.root / "tool/unrelated.py").write_text("pending")
        self.call("cleanup", "--name", "downloads", "--yes")
        self.assertTrue((self.root / "tool/unrelated.py").exists())
        self.assertEqual(self.call("status")["workspaces"], [])

    def test_active_leases_prevent_cleanup_and_shared_build_contention(self):
        self.create()
        with lease(self.state / "verify.lock"):
            self.assertTrue(self.call("status")["verificationBusy"])
            self.call("cleanup", "--name", "downloads", "--yes", expected=2)
            self.call("verify", "--name", "downloads", expected=2)
        with lease(self.state / "registry.lock"):
            self.create("next", "app/test", expected=2)
        self.assertEqual(len(self.call("status")["workspaces"]), 1)

    def test_stale_reservations_need_explicit_clean_release(self):
        with patch("workspaces.time.time", return_value=100):
            self.create()
        self.assertTrue(self.call("status")["workspaces"][0]["stale"])
        self.create("other", expected=2)
        self.call("cleanup", "--name", "downloads", "--yes")
        self.create("other")

    def test_workspace_verification_uses_portable_script_and_distinct_homes(self):
        self.create("first", "engine/src/data/downloads.rs")
        self.create("second", "app/test")
        (self.root / "tool/dev.py").write_text(
            "import os, sys, pathlib\n"
            "assert sys.argv[1:] == ['verify', '--feature', 'downloads', '--json']\n"
            "path = pathlib.Path(os.environ['NEXTREADER_DEV_HOME'])\n"
            "tmp = pathlib.Path(os.environ['TMPDIR'])\n"
            "assert tmp.parent == path.parent and tmp.is_dir()\n"
            "assert os.environ['TMP'] == os.environ['TEMP'] == str(tmp)\n"
            "(path / 'owned').write_text('test')\n"
            + self.success_report("first"),
            encoding="utf-8",
        )
        for name in ("first", "second"):
            self.assertEqual(self.call("verify", "--name", name)["status"], "passed")
            home = self.state / name / "home"
            self.assertEqual((home / "owned").read_text(), "test")
            self.call("cleanup", "--name", name, "--yes", expected=2)
            self.assertTrue((home / "owned").exists())
        (self.root / "tool/dev.py").write_text("raise SystemExit(9)")
        result = self.call("verify", "--name", "first", expected=1)
        self.assertEqual(result["status"], "failed")

    def test_incomplete_child_and_raw_logs_never_report_success(self):
        self.create()
        script = self.root / "tool/dev.py"
        script.write_text("print('sensitive-example')")
        self.call("verify", "--name", "downloads", expected=1)
        script.write_text("print('{\"schemaVersion\":1,\"status\":\"passed\",\"plans\":[]}')")
        self.call("verify", "--name", "downloads", expected=1)
        script.write_text(
            "import json\n"
            "print(json.dumps({'schemaVersion': 1, 'status': 'failed', 'plans': [{'results': ["
            "{'id': 'rust.test', 'status': 'failed'},"
            "{'id': 'sensitive-example', 'status': 'failed'}]}]}))\n"
            "raise SystemExit(1)\n"
        )
        result = self.call("verify", "--name", "downloads", expected=1)
        self.assertEqual(result["issues"], ["rust.test"])

    def test_isolated_cargo_target_is_optional_and_preserved_when_populated(self):
        created = self.create("dedicated", "engine/tests", "--isolated-build")
        self.assertIn("isolatedBuild", created["workspace"]["resources"])
        script = self.root / "tool/dev.py"
        script.write_text(
            "from pathlib import Path\n"
            "import json, os\n"
            "target = Path(os.environ['CARGO_TARGET_DIR'])\n"
            "assert target == Path(os.environ['NEXTREADER_DEV_HOME']).parent / 'cargo'\n"
            "(target / 'artifact').write_text('built')\n"
            + self.success_report("dedicated")
        )
        self.call("verify", "--name", "dedicated")
        self.call("cleanup", "--name", "dedicated", "--yes", expected=2)
        self.assertTrue((self.state / "dedicated/cargo/artifact").exists())

    def test_runtime_marker_must_match_before_reuse_or_cleanup(self):
        self.create("safe", "app/test", "--browser")
        runtime = self.state / "safe"
        marker = runtime / ".workspace.json"
        marker.write_text('{"owner":"sensitive-example"}')
        self.call("cleanup", "--name", "safe", "--yes", expected=2)
        self.call("verify", "--name", "safe", expected=2)
        self.assertTrue((runtime / "browser").is_dir())
        self.assertIn("sensitive-example", marker.read_text())

    def test_foreign_registry_or_runtime_is_never_claimed(self):
        self.state.mkdir(parents=True)
        foreign = self.state / "downloads"
        foreign.mkdir()
        self.assertTrue(self.call("status")["unregisteredEntries"])
        self.create(expected=2)
        self.assertTrue(foreign.is_dir())
        marker = self.state / "registry.json"
        marker.write_text('{"owner":"sensitive-example"}')
        self.call("status", expected=2)
        self.create("other", expected=2)
        self.assertIn("sensitive-example", marker.read_text())

    def test_corrupt_registry_cannot_authorize_an_existing_worker(self):
        self.create("safe", "app/test", "--browser")
        path = self.state / "registry.json"
        original = path.read_text()
        record = json.loads(original)
        record["items"]["safe"]["scopes"] = ["../sensitive-example"]
        path.write_text(json.dumps(record))
        self.call("cleanup", "--name", "safe", "--yes", expected=2)
        path.write_text('{"owner":"sensitive-example",' + original[1:])
        self.call("cleanup", "--name", "safe", "--yes", expected=2)
        self.assertTrue((self.state / "safe/browser").exists())

    def test_scope_and_runtime_symlinks_are_refused(self):
        outside = self.root / "unknown"
        outside.mkdir()
        link = self.root / "app/lib/features/link"
        try:
            link.symlink_to(outside, target_is_directory=True)
        except OSError:
            self.skipTest("Creating symlinks requires OS support")
        self.create("one", "app/lib/features/link/a.dart", expected=2)
        self.create()
        (self.state / "downloads").symlink_to(outside, target_is_directory=True)
        self.call("verify", "--name", "downloads", expected=2)
        self.call("cleanup", "--name", "downloads", "--yes", expected=2)
        self.assertTrue(outside.is_dir())


if __name__ == "__main__":
    unittest.main()
