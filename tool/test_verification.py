"""Offline tests for affected verification. No SDK or real user profile required."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
import zipfile
from unittest.mock import patch

if __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from verification import VerificationError
from verification.changes import Changes, discover
from verification.cli import main, parse
from verification.evidence import capture
from verification.plan import Step, build_plan
from verification.run import execute
from verification.scopes import FEATURES


ROOT = Path(__file__).resolve().parents[1]


class NativeAssetTargets(unittest.TestCase):
    def test_flutter_test_hosts_are_declared_for_the_rust_hook(self):
        with (ROOT / "engine/rust-toolchain.toml").open("rb") as file:
            targets = tomllib.load(file)["toolchain"]["targets"]
        for host in ("x86_64-unknown-linux-gnu", "x86_64-pc-windows-msvc"):
            with self.subTest(host=host):
                self.assertIn(host, targets)


class Discovery(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.git("init", "--quiet")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "core.autocrlf=false", *args],
            cwd=self.root, text=True, stderr=subprocess.PIPE,
        ).strip()

    def write(self, name, value):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(value, encoding="utf-8")

    def baseline(self):
        self.git("add", ".")
        # A tree is a valid explicit comparison base; no commit is needed.
        return self.git("write-tree")

    def test_includes_both_rename_scopes_deleted_staged_dirty_and_untracked(self):
        self.write("app/lib/features/reader/a.dart", "reader")
        self.write("app/test/reader/old_test.dart", "test")
        self.write("engine/src/data/downloads.rs", "downloads")
        base = self.baseline()
        renamed = "app/lib/features/speech/new file.dart"
        (self.root / renamed).parent.mkdir()
        self.git("mv", "app/lib/features/reader/a.dart", renamed)
        self.git("rm", "--quiet", "-f", "app/test/reader/old_test.dart")
        self.write("engine/src/data/downloads.rs", "changed")
        self.write("tool/l10n/omnira/messages.json", "{}")
        self.git("add", "tool")
        self.write("app/test/translation/á_test.dart", "test")
        self.write(".gitignore", ".ignored\n")
        self.write(".ignored", "do not collect")
        result = discover(self.root, base)
        self.assertEqual(set(result.paths), {
            "app/lib/features/reader/a.dart", renamed,
            "app/test/reader/old_test.dart", "engine/src/data/downloads.rs",
            "tool/l10n/omnira/messages.json", "app/test/translation/á_test.dart",
            ".gitignore",
        })
        self.assertEqual(result.counts["renamed"], 1)
        self.assertEqual(result.counts["deleted"], 1)
        self.assertEqual(result.counts["untracked"], 2)

    def test_unborn_all_zero_and_staged_then_reverted_worktree(self):
        self.write("README.md", "old")
        tree = self.baseline()
        self.write("README.md", "staged")
        self.git("add", ".")
        self.write("README.md", "old")
        self.write("docs/new.md", "other")
        for base in ("HEAD", "0" * 40, tree):
            with self.subTest(base=base):
                self.assertEqual(set(discover(self.root, base).paths),
                                 {"README.md", "docs/new.md"})

    def test_missing_base_and_conflicts_are_explicit_errors(self):
        for base in ("private-branch", "--output=out", "HEAD\nother"):
            with self.assertRaises(ValueError) as error:
                discover(self.root, base)
            self.assertNotIn(base, str(error.exception))
        self.write("a", "fixture")
        tree = self.baseline()
        blob = self.git("rev-parse", ":a")
        subprocess.run(["git", "update-index", "--index-info"], input=(
            f"0 {'0'*len(blob)}\ta\n100644 {blob} 1\ta\n100644 {blob} 2\ta\n"
            f"100644 {blob} 3\ta\n"
        ).encode("ascii"), cwd=self.root, check=True)
        with self.assertRaisesRegex(ValueError, "conflict"):
            discover(self.root, tree)

    def commit_files(self):
        self.git("add", "--all")
        self.git("-c", "user.name=Verifier", "-c", "user.email=check@example.invalid",
                 "-c", "core.hooksPath=.git/no-hooks", "-c", "commit.gpgsign=false",
                 "commit", "-qm", "Synthetic input")
        return self.git("rev-parse", "HEAD")

    def test_pinned_commits_select_the_same_paths_and_retain_both_sides_of_renames(self):
        self.write("tool/verification/original.py", "before")
        self.write("tool/verification/remove.py", "remove")
        self.write("tool/verification/edit.py", "edit")
        base = self.commit_files()
        self.git("mv", "tool/verification/original.py", "tool/verification/renamed item.py")
        self.git("rm", "-q", "tool/verification/remove.py")
        self.write("tool/verification/edit.py", "after")
        self.write("tool/verification/new.py", "new")
        head = self.commit_files()
        snapshot = capture(self.root)
        self.assertTrue(snapshot.clean)
        self.assertEqual(snapshot.revision, head)
        for ref in (base, "HEAD~1", "HEAD", "0" * 40):
            with self.subTest(ref=ref):
                self.assertEqual(discover(self.root, ref, snapshot=snapshot), discover(self.root, ref))
        changed = discover(self.root, base, snapshot=snapshot)
        self.assertEqual(changed.counts, {"added": 1, "deleted": 1, "modified": 1, "renamed": 1})
        self.assertIn("tool/verification/original.py", changed.paths)
        self.assertIn("tool/verification/renamed item.py", changed.paths)

    def test_changed_inputs_and_unborn_heads_use_the_full_index_and_worktree(self):
        self.write("reader.py", "original")
        for stage in ("unborn", "dirty"):
            if stage == "dirty":
                self.commit_files()
                self.write("reader.py", "staged")
                self.git("add", "reader.py")
                self.write("reader.py", "original")
                self.write("new.py", "new")
            snapshot = capture(self.root)
            self.assertFalse(snapshot.clean)
            affected = discover(self.root, "HEAD", snapshot=snapshot)
            self.assertEqual(affected, discover(self.root, "HEAD"))
            self.assertIn("reader.py", affected.paths)
        self.assertIn("new.py", affected.paths)

    def test_verification_requires_checkout_root_before_and_after_first_commit(self):
        self.write("tool/reader.py", "original")
        for state in ("unborn", "committed"):
            if state == "committed":
                self.commit_files()
            subfolder = self.root / "tool"
            for base in ("HEAD", "0" * 40):
                with self.assertRaises(VerificationError):
                    discover(subfolder, base)
            with self.assertRaises(VerificationError):
                capture(subfolder)

    def test_the_queue_keeps_independent_before_and_after_evidence_with_fewer_git_calls(self):
        import integration_queue as queue

        self.write("tool/verification/example.py", "one")
        base = self.commit_files()
        self.write("tool/verification/example.py", "two")
        head = self.commit_files()

        def run(steps, *args, **kwargs):
            return [{"id": step.key, "elapsedMs": 1, "status": "passed", "exitCode": 0}
                    for step in steps]

        with patch("verification.cli.execute", run), patch(
            "verification.changes.subprocess.run", wraps=subprocess.run
        ) as commands:
            result = queue._verified(self.root, head, "feature", base, [{"feature": "tooling"}])
        self.assertEqual(result["status"], "passed")
        self.assertTrue(result["evidence"]["unchanged"])
        calls = [call.args[0] for call in commands.call_args_list if call.args[0][0] == "git"]
        self.assertEqual(sum("status" in call for call in calls), 4)
        self.assertLessEqual(len(calls), 16)


class Selection(unittest.TestCase):
    def plan(self, *paths, args=("verify", "--changed"), windows=True, root=ROOT):
        return build_plan(root, parse(args), paths, windows=windows)

    def commands(self, *paths, **kwargs):
        plan = self.plan(*paths, **kwargs)
        return {step.key: step.argv for step in plan.steps}

    def test_headless_cli_path_runs_both_command_contracts(self):
        steps = self.commands("engine/cli/src/context.rs")
        self.assertIn("omnira_cli", steps["cli.test"])
        self.assertIn("omnira_source_cli", steps["source-cli.test"])
        self.assertIn("omnira_cli", steps["rust.clippy"])
        self.assertNotIn("flutter.pub", steps)

    def test_worker_selects_persistence_and_retry_with_fixture_first(self):
        steps = self.commands("engine/src/data/downloads/worker.rs")
        self.assertIn("downloads", steps["rust.test"])
        self.assertIn("migration", steps["rust.test"])
        self.assertIn("--lib", steps["rust.test"])
        self.assertIn("--locked", steps["rust.test"])
        self.assertNotIn("--workspace", steps["rust.test"])
        self.assertLess(list(steps).index("rust.fixture"), list(steps).index("rust.test"))
        self.assertNotIn("flutter.test", steps)

    def test_feature_reaches_related_widgets_and_real_http_contracts(self):
        steps = self.commands(args=("verify", "--feature", "downloads"))
        self.assertIn("test/downloads", steps["flutter.test"])
        self.assertIn("test/shelf", steps["flutter.test"])
        self.assertIn("test/bridge/http_api_test.dart", steps["flutter.test"])
        self.assertIn("omnira_server", steps["server.test"])
        self.assertIn("contracts.models", steps)
        self.assertNotIn("native.windows", steps)

    def test_contract_verification_checks_owned_generation_inputs_without_rewriting(self):
        for args in (("verify", "--full"), ("verify", "--level", "release"),
                     ("verify", "--feature", "downloads"), ("verify", "--changed")):
            with self.subTest(args=args):
                paths = ("engine/src/api.rs",) if "--changed" in args else ()
                steps = self.commands(*paths, args=args)
                self.assertEqual(tuple(steps["contracts.audit"]), (
                    "python", "-B", "tool/contracts.py", "verify", "--require-stamp",
                ))
        self.assertNotIn("contracts.audit", self.commands(args=("test", "--rust")))

    def test_shared_contracts_schema_l10n_and_network_cover_dependents(self):
        for api in ("engine/src/api.rs", "engine/src/frb_generated.rs",
                    "app/lib/bridge/generated/domain/example.dart",
                    "app/lib/bridge/http/wire_models.dart"):
            with self.subTest(api=api):
                steps = self.commands(api)
                self.assertIn("contracts.models", steps)
                self.assertTrue("--workspace" in steps["rust.test"] or "server.test" in steps)
                self.assertIn("flutter.test", steps)
        schema = self.commands("engine/src/data/downloads.sql")
        self.assertTrue("--workspace" in schema["rust.test"] or
                        {"migration", "restore", "backup"}.issubset(schema["rust.test"]))
        labels = self.commands("app/assets/l10n/es.json")
        self.assertIn("l10n.check", labels)
        self.assertTrue("test" in labels["flutter.test"] or
                        "test/l10n" in labels["flutter.test"])
        networking = self.commands("engine/src/data/service_http/client.rs")
        self.assertTrue("--workspace" in networking["rust.test"] or
                        {"speech_service", "translation_service", "cloud_sync"}.issubset(
                            networking["rust.test"]))

    def test_changed_dart_feature_does_not_run_everything(self):
        steps = self.commands("app/lib/features/reader/presentation/chapter.dart")
        self.assertIn("test/reader", steps["flutter.test"])
        self.assertIn("lib/features/reader", steps["flutter.analyze"])
        self.assertIn("flutter.format", steps)
        self.assertNotIn("rust.test", steps)
        self.assertIn("architecture", steps)

    def test_shared_dart_and_dependency_changes_widen_the_plan(self):
        for path in ("app/pubspec.lock", "app/lib/design/controls.dart",
                     "app/lib/features/library/domain/library.dart"):
            self.assertIn("test", self.commands(path)["flutter.test"])
        for path in ("engine/Cargo.lock", "engine/src/domain/mod.rs"):
            self.assertIn("--workspace", self.commands(path)["rust.test"])
        self.assertIn("tooling.verification", self.commands("tool/dev.ps1"))

    def test_playground_and_the_shared_source_control_have_focused_coverage(self):
        for path in ("app/playground/main.dart", "app/test/playground/visual_test.dart",
                     "app/lib/features/sources/presentation/installed_source_tile.dart"):
            steps = self.commands(path)
            self.assertIn("playground", steps["flutter.format"])
            self.assertIn("test/playground", steps["flutter.test"])
            if "installed_source_tile" in path:
                self.assertIn("test/sources", steps["flutter.test"])

    def test_runner_and_metrics_changes_require_the_tooling_suite(self):
        for path in ("tool/test_cargo_failures.py", "tool/test_flutter_failures.py",
                     "tool/integration_candidate.py", "tool/integration_queue.py",
                     "tool/test_integration_queue.py", "tool/dev_metrics.py",
                     "tool/test_dev_metrics.py", "tool/test_ledger.py", "tool/test_evidence.py"):
            with self.subTest(path=path):
                commands = self.commands(path)
                self.assertIn("tooling.verification", commands)
                self.assertNotIn("rust.test", commands)
                self.assertNotIn("flutter.test", commands)

    def test_unknown_changes_fall_back_and_missing_test_mapping_cannot_skip(self):
        for name in ("plugins/custom/tool.bin", "engine/src/new_model.rs",
                     "app/lib/features/drama/presentation/a.dart"):
            plan = self.plan(name)
            self.assertTrue(plan.fallback)
            self.assertIn("rust.test", [s.key for s in plan.steps])
            self.assertIn("flutter.test", [s.key for s in plan.steps])
        with tempfile.TemporaryDirectory() as tmp:
            plan = self.plan(args=("test", "--feature", "downloads"), root=Path(tmp))
            self.assertTrue(plan.fallback)
            self.assertIn("--workspace", next(s.argv for s in plan.steps if s.key == "rust.test"))

    def test_every_registered_feature_has_current_test_targets(self):
        for feature in FEATURES:
            with self.subTest(feature=feature):
                plan = self.plan(args=("verify", "--feature", feature))
                self.assertFalse(plan.fallback, plan.reasons)
                self.assertTrue(plan.steps)
                self.assertEqual(len(plan.steps), len({step.key for step in plan.steps}))

    def test_changed_integration_tests_always_include_the_changed_target(self):
        for path in (ROOT / "engine/tests").glob("*.rs"):
            with self.subTest(target=path.stem):
                command = self.commands("engine/tests/" + path.name)["rust.test"]
                self.assertTrue(path.stem in command or "--workspace" in command)

    def test_explicit_suites_and_feature_scopes_combine(self):
        steps = self.commands("app/lib/features/speech/ui.dart",
                              args=("test", "--changed", "--feature", "reader", "--rust"))
        self.assertIn("test/reader", steps["flutter.test"])
        self.assertIn("test/speech", steps["flutter.test"])
        self.assertIn("--workspace", steps["rust.test"])
        self.assertNotIn("rust.format", steps)
        web = self.commands(args=("test", "--web"))
        self.assertIn("web.build", web)
        self.assertIn("server.test", web)
        self.assertIn("test/bridge/http_api_test.dart", web["flutter.test"])

    def test_milestone_is_broad_release_includes_packaging_and_benchmark_gate(self):
        full = self.commands(args=("verify", "--full"))
        self.assertTrue({"rust.format", "rust.clippy", "rust.test", "flutter.format",
                         "flutter.analyze", "flutter.test", "architecture", "l10n.check",
                         "native.windows", "web.build", "web.lan"}.issubset(full))
        self.assertIn("--workspace", full["rust.test"])
        self.assertIn("test", full["flutter.test"])
        self.assertIn("--concurrency=3", full["flutter.test"])
        self.assertIn("test_*.py", full["tooling.verification"])
        self.assertNotIn("native.android", full)
        release = self.commands(args=("verify", "--level", "release"))
        self.assertTrue({"android.package", "performance.regression"}.issubset(release))

    def test_only_release_builds_refresh_the_flutter_plugin_registrant(self):
        release = self.plan(args=("verify", "--level", "release"))
        steps = {step["id"]: step for step in release.describe()["checks"]}
        self.assertEqual(steps["flutter.pub"]["argv"],
                         ["flutter", "pub", "get", "--enforce-lockfile"])
        self.assertIn("-Arm64Release", steps["android.package"]["argv"])
        for key in ("web.build", "android.build", "windows.package"):
            self.assertIn("flutter.pub", steps[key]["requires"])
            self.assertIn("--release", steps[key]["argv"])
            self.assertNotIn("--no-pub", steps[key]["argv"])
        for key in ("flutter.test", "flutter.analyze"):
            self.assertIn("--no-pub", steps[key]["argv"])
        debug = self.commands("app/android/app/build.gradle.kts", args=("verify", "--changed", "--web"))
        for key in ("web.build", "android.build"):
            self.assertIn("--debug", debug[key])
            self.assertIn("--no-pub", debug[key])
        self.assertIn("--no-wasm-dry-run", debug["web.build"])

    def test_test_defaults_to_widgets_and_bounds_feature_concurrency(self):
        self.assertIn("test", self.commands(args=("test",))["flutter.test"])
        scoped = self.commands(args=("test", "--feature", "downloads"))
        self.assertIn("--concurrency=3", scoped["flutter.test"])

    def test_native_device_is_explicit_and_never_uses_flutter_android_teardown(self):
        steps = self.commands(args=("test", "--native", "--device", "emulator-5554"))
        self.assertIn("tool/dev.ps1", steps["native.android"])
        self.assertIn("native", steps["native.android"])
        self.assertNotIn("flutter", steps["native.android"])
        self.assertNotIn("native.windows", steps)
        unsupported = self.plan(args=("test", "--native"), windows=False)
        self.assertTrue(any(step.unavailable for step in unsupported.steps))

    def test_no_changes_and_docs_only_are_explicit(self):
        self.assertFalse(self.plan().steps)
        self.assertTrue(self.plan().reasons)
        self.assertTrue(self.plan("docs/web-server.md").reasons)
        self.assertNotIn("rust.test", self.commands("docs/engineering/guide.md"))


class Invocation(unittest.TestCase):
    def setUp(self):
        # Mocked runs must leave the checkout's caches and receipts alone.
        self.enterContext(patch("build_cache.maintain"))
        self.enterContext(patch("verification.cli.ledger.save", return_value=None))
        self.enterContext(patch("verification.run.reserve",
                                side_effect=lambda *args: contextlib.nullcontext(True)))

    def cli(self, *args):
        output, error = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(error):
            status = main([*args, "--json"])
        self.assertEqual(error.getvalue(), "")
        return status, json.loads(output.getvalue())

    def test_invalid_requests_are_structured_and_redacted(self):
        for args in (("verify", "--feature", "not-a-real-feature"),
                     ("verify", "--full", "--level", "fast"),
                     ("test", "--full", "--rust"),
                     ("verify", "--device", "secret"),
                     ("test", "--native", "--device", "-NoProfile"),
                     ("verify", "--base", ""),
                     ("verify", "--private=secret"),
                     ("test", "--compare-full", "--full")):
            with self.subTest(args=args):
                status, result = self.cli(*args, "--dry-run")
                self.assertEqual(status, 2)
                self.assertEqual(result["status"], "error")
                self.assertNotIn("secret", json.dumps(result))

    def test_public_dry_run_works_outside_project_root(self):
        with tempfile.TemporaryDirectory() as work:
            result = subprocess.run(
                [sys.executable, "-B", str(ROOT / "tool/verification"), "verify",
                 "--feature", "downloads", "--dry-run", "--json"],
                cwd=work, capture_output=True, check=True,
            )
        self.assertFalse(result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["status"], "planned")
        self.assertEqual(report["plans"][0]["features"], ["downloads"])
        self.assertTrue(report["plans"][0]["checks"])

    def test_dry_run_never_executes_steps_or_leaks_device(self):
        with patch("verification.run.subprocess.run", side_effect=AssertionError):
            status, result = self.cli("test", "--native", "--device", "private-123", "--dry-run")
        self.assertEqual(status, 0)
        self.assertEqual(result["status"], "planned")
        self.assertNotIn("private-123", json.dumps(result))
        self.assertNotIn(str(ROOT), json.dumps(result))

    def test_compare_full_records_broader_failures_and_executes_required_checks_afresh(self):
        calls = []

        def fake(step, root):
            calls.append(step.key)
            return 7 if step.key == "web.build" else 0

        with patch("verification.run.invoke", side_effect=fake):
            status, result = self.cli("test", "--feature", "reader", "--compare-full")
        self.assertEqual(status, 1)
        self.assertIn("web.build", result["comparison"]["possibleOmissions"])
        self.assertEqual(calls.count("rust.fixture"), 2)

    def test_broad_comparison_describes_real_changes_and_keeps_android_checks(self):
        changes = Changes("a" * 40, ("app/android/app/build.gradle.kts",), {"modified": 1})
        with patch("verification.cli.discover", return_value=changes):
            _, report = self.cli("verify", "--changed", "--compare-full", "--dry-run")
        broad = report["plans"][1]
        self.assertNotIn("No changed files", " ".join(broad["reasons"]))
        self.assertIn("android.build", [s["id"] for s in broad["checks"]])

    def test_tool_unavailability_is_incomplete_and_never_blames_test_coverage(self):
        def fake(step, root):
            if step.key == "web.build":
                raise OSError("private host")
            return 0

        with patch("verification.run.invoke", side_effect=fake):
            status, result = self.cli("test", "--feature", "reader", "--compare-full")
        self.assertEqual(status, 1)
        self.assertEqual(result["comparison"]["status"], "incomplete")
        self.assertEqual(result["comparison"]["possibleOmissions"], [])
        self.assertNotIn("private host", json.dumps(result))

    def test_interrupt_and_ambiguous_runtime_errors_are_private(self):
        for error, expected in ((KeyboardInterrupt(), 130), (ValueError("private host"), 2)):
            with patch("verification.run.invoke", side_effect=error):
                status, result = self.cli("test", "--flutter")
            self.assertEqual(status, expected)
            self.assertEqual(result["status"], "error")
            self.assertNotIn("private host", json.dumps(result))

    def test_execution_has_no_shell_or_raw_diagnostics_and_blocks_dependents(self):
        steps = [Step("setup", ("tool", "literal;value")),
                 Step("dependent", ("unsafe",), requires=("setup",)),
                 Step("independent", ("tool", "ok"))]
        with patch("verification.run.subprocess.run") as run:
            run.side_effect = [OSError("secret/host/path"), subprocess.CompletedProcess([], 0)]
            report = execute(steps, ROOT)
        self.assertEqual([r["status"] for r in report], ["failed", "blocked", "passed"])
        self.assertNotIn("secret", json.dumps(report))
        self.assertEqual(run.call_count, 2)
        self.assertFalse(run.call_args.kwargs.get("shell"))
        self.assertIs(run.call_args.kwargs["stderr"], subprocess.DEVNULL)

    def test_batch_tools_use_the_resolved_sdk_and_static_tokens(self):
        steps = self._flutter_steps()
        with patch("verification.run.shutil.which",
                   side_effect=lambda name: f"C:/Test sdk/bin/{name}.bat"), \
                patch("verification.run.flutter_result",
                      side_effect=lambda *a, **kw: (run(*a, **kw).returncode, ())), \
                patch("verification.run.subprocess.run") as run:
            run.return_value.returncode = 0
            result = execute(steps, ROOT)
        self.assertTrue(all(entry["status"] == "passed" for entry in result))
        for step, call in zip(steps, run.call_args_list, strict=True):
            command = call.args[0]
            self.assertEqual(command[0], f"C:/Test sdk/bin/{step.argv[0]}.bat")
            self.assertEqual(command[1:], list(step.argv[1:]))
            self.assertFalse(call.kwargs["shell"])

    @patch.dict("os.environ", FLUTTER_HOST_ARCH="x64")
    def test_windows_package_rejects_static_libraries_only_in_runtime_bundle(self):
        plan = build_plan(ROOT, parse(("verify", "--level", "release")), (), windows=True)
        steps = [step for step in plan.steps if step.key in ("flutter.pub", "windows.package")]
        with tempfile.TemporaryDirectory() as work, patch("verification.run.invoke", return_value=0):
            root = Path(work)
            build = root / "app/build/windows/x64"
            build.mkdir(parents=True)
            (root / "app/pubspec.lock").write_bytes(b"enforced")
            self.assertEqual(execute(steps, root)[-1]["status"], "failed")
            bundle = build / "runner/Release"
            bundle.mkdir(parents=True)
            self.assertEqual(execute(steps, root)[-1]["status"], "failed")
            stale = build.parent / "arm64/runner/Release"
            stale.mkdir(parents=True)
            (stale / "omnira.exe").write_bytes(b"old")
            self.assertEqual(execute(steps, root)[-1]["status"], "failed")
            (stale / "omnira_vault.lib").touch()
            (bundle / "omnira.exe").touch()
            self.assertEqual(execute(steps, root)[-1]["status"], "failed")
            (bundle / "omnira.exe").write_bytes(b"fixture")
            (build / "omnira_speech.lib").touch()
            self.assertEqual(execute(steps, root)[-1]["status"], "passed")
            for name in ("omnira_speech.lib", "omnira_vault.lib"):
                with self.subTest(name=name):
                    (bundle / name).touch()
                    result = execute(steps, root)[-1]
                    self.assertEqual(result["status"], "failed")
                    self.assertEqual(result["exitCode"], 1)
                    self.assertNotIn(root.name, json.dumps(result))
                    self.assertNotIn(name, json.dumps(result))
                    (bundle / name).unlink()
            with patch.dict("os.environ", FLUTTER_HOST_ARCH="arm64"):
                (stale / "omnira.exe").write_bytes(b"fixture")
                self.assertEqual(execute(steps, root)[-1]["status"], "failed")
                (stale / "omnira_vault.lib").unlink()
                self.assertEqual(execute(steps, root)[-1]["status"], "passed")

    @staticmethod
    def _release_apk(root, payload):
        apk = root / "app/build/app/outputs/flutter-apk/app-release.apk"
        apk.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as package:
            package.writestr("lib/arm64-v8a/libapp.so", payload)

    def test_android_package_rejects_home_path_inside_compressed_aot(self):
        plan = build_plan(ROOT, parse(("verify", "--level", "release")), (), windows=True)
        steps = [step for step in plan.steps if step.key in ("flutter.pub", "android.build", "android.package")]
        with tempfile.TemporaryDirectory() as work, patch("verification.run.invoke", return_value=0):
            root = Path(work)
            home = root / "private-android-profile"
            (root / "app").mkdir()
            (root / "app/pubspec.lock").write_bytes(b"enforced")
            with patch.object(Path, "home", return_value=home):
                for base, expected in ((root / "build", "passed"), (home, "failed")):
                    source = base / "app/.dart_tool/flutter_build/dart_plugin_registrant.dart"
                    self._release_apk(root, source.as_posix().encode())
                    report = execute(steps, root)
                    self.assertEqual([s["status"] for s in report], ["passed", "passed", expected])
                    self.assertNotIn(home.name, json.dumps(report))

    @patch.dict("os.environ", FLUTTER_HOST_ARCH="x64")
    def test_windows_package_rejects_home_path_in_aot_beside_clean_runner(self):
        plan = build_plan(ROOT, parse(("verify", "--level", "release")), (), windows=True)
        steps = [step for step in plan.steps if step.key in ("flutter.pub", "windows.package")]
        with tempfile.TemporaryDirectory() as work, patch("verification.run.invoke", return_value=0):
            root = Path(work)
            home = root / "private-windows-profile"
            bundle = root / "app/build/windows/x64/runner/Release"
            (bundle / "data").mkdir(parents=True)
            (bundle / "omnira.exe").write_bytes(b"fixture")
            (root / "app/pubspec.lock").write_bytes(b"enforced")
            with patch.object(Path, "home", return_value=home):
                for base, expected in ((root / "build", "passed"), (home, "failed")):
                    source = base / "app/.dart_tool/flutter_build/dart_plugin_registrant.dart"
                    (bundle / "data/app.so").write_bytes(str(source).encode("utf-16-le"))
                    report = execute(steps, root)
                    self.assertEqual([s["status"] for s in report], ["passed", expected])
                    self.assertNotIn(home.name, json.dumps(report))

    @patch.dict("os.environ", FLUTTER_HOST_ARCH="x64")
    def test_release_build_cannot_replace_the_enforced_flutter_lock(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            lock = root / "app/pubspec.lock"
            lock.parent.mkdir()
            plan = build_plan(ROOT, parse(("verify", "--level", "release")), (), windows=True)
            steps = [step for step in plan.steps if step.key in
                     ("flutter.pub", "android.build", "android.package", "windows.package")]

            def command(argv, **kwargs):
                if argv[1:3] == ["build", "apk"]:
                    lock.write_bytes(b"private replacement")
                return subprocess.CompletedProcess(argv, 0)

            lock.write_bytes(b"enforced")
            with patch("verification.run.shutil.which", return_value="flutter"), \
                    patch("verification.run.subprocess.run", side_effect=command) as run:
                report = execute(steps, root)
            self.assertEqual([row["status"] for row in report],
                             ["passed", "failed", "blocked", "failed"])
            self.assertEqual(run.call_count, 2)
            self.assertIn("pubspec.lock", report[1]["hint"])
            self.assertNotIn("private replacement", json.dumps(report))
            self.assertEqual(lock.read_bytes(), b"private replacement")
            self._release_apk(root, b"fixture")
            bundle = root / "app/build/windows/x64/runner/Release"
            bundle.mkdir(parents=True)
            (bundle / "omnira.exe").write_bytes(b"fixture")
            with patch("verification.run.shutil.which", return_value="flutter"), \
                    patch("verification.run.subprocess.run", return_value=subprocess.CompletedProcess([], 0)):
                self.assertTrue(all(row["status"] == "passed" for row in execute(steps, root)))

    @staticmethod
    def _flutter_steps():
        return [s for s in build_plan(
            ROOT, parse(("verify", "--feature", "downloads")), (), windows=True,
        ).steps if s.key.startswith("flutter.")]


if __name__ == "__main__":
    unittest.main()
