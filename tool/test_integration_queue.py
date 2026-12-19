"""Temporary Git histories and the real verification planner. Never launch SDKs."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import integration_candidate as candidate
import integration_queue as queue
from owned_files import lease
from verification.evidence import InputSnapshot
import workspaces


def git(root, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
    return subprocess.run(
        ["git", "--no-optional-locks", "-c", "user.name=Queue Test",
         "-c", "user.email=queue@example.invalid", *args],
        cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True,
        check=True, timeout=30,
    ).stdout.decode("utf-8").strip()


class QueueTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        git(self.root, "init", "-q")
        (self.root / ".gitignore").write_text("/.local/\n", encoding="utf-8")
        git(self.root, "add", ".gitignore")
        git(self.root, "commit", "-qm", "base")
        self.base = git(self.root, "rev-parse", "HEAD")
        self.state = self.root / ".local/queue"
        self.path = self.root / ".local/task.json"
        self.path.parent.mkdir()
        self.queue = {"schemaVersion": 1, "id": "reader", "base": self.base, "tasks": []}
        self.calls = []
        self.report = queue.cli.report_for
        self.inject = None
        for change in (
            patch.object(queue, "ROOT", self.root),
            patch.object(workspaces, "ROOT", self.root),
            patch.object(queue.cli, "report_for", self.verify),
            patch.object(queue.cli, "execute", self.execute),
        ):
            change.start()
            self.addCleanup(change.stop)

    def task(self, name, *, path=None, parent=None, after=(), pinned=True):
        path = path or f"tool/{name}.py"
        head = None
        if pinned:
            git(self.root, "checkout", "-q", "--detach", parent or self.base)
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f"# sensitive-example {name}\n", encoding="utf-8")
            git(self.root, "add", "--", path)
            git(self.root, "commit", "-qm", "synthetic task")
            head = git(self.root, "rev-parse", "HEAD")
            git(self.root, "branch", "task-" + name, head)
            git(self.root, "checkout", "-q", "--detach", self.base)
        row = {"id": name, "feature": "tooling", "scopes": [path],
               "owner": "tooling", "dependsOn": list(after)}
        if parent:
            row["base"] = parent
        if head:
            row["head"] = head
        self.queue["tasks"].append(row)
        return row

    @staticmethod
    def execute(steps, root, **kwargs):
        # Exercise the actual evidence, selector and CLI. Never run SDK commands.
        return [{"id": step.key, "elapsedMs": 1, "status": "passed", "exitCode": 0} for step in steps]

    def verify(self, root, args):
        self.assertTrue(root.is_relative_to(self.state))
        self.assertFalse(root.is_symlink())
        for variable in ("NEXTREADER_DATA_DIR", "NEXTREADER_DEV_HOME", "TMP", "CARGO_TARGET_DIR"):
            self.assertTrue(Path(os.environ[variable]).is_relative_to(self.state))
        self.assertEqual(git(root, "branch", "--show-current"), "")
        report = self.report(root, args)
        changed = tuple(git(root, "diff", "--name-only", self.base, "HEAD").splitlines())
        self.calls.append((root, args.level, changed, report["evidence"]["revision"]))
        if self.inject:
            self.inject(root, report)
        return report

    def call(self, action="plan", *args, expected=0, save=True):
        if save:
            self.path.write_text(json.dumps(self.queue), encoding="utf-8")
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = queue.main([action, "--manifest", ".local/task.json", "--json", *args])
        self.assertEqual(code, expected, out.getvalue())
        self.assertEqual(err.getvalue(), "")
        self.assertNotIn(str(self.root), out.getvalue())
        self.assertNotIn("sensitive-example", out.getvalue())
        document = json.loads(out.getvalue())
        self.assertEqual(document["schemaVersion"], 1)
        return document

    def check(self, *args, expected=0):
        return self.call("check", "--trust-code", *args, expected=expected)

    def test_preview_never_executes_code_or_creates_state_and_orders_dependencies(self):
        first = self.task("catalog")
        self.task("review", parent=first["head"], after=("catalog",))
        self.task("reader")
        for action in ("plan", "status", "check"):
            report = self.call(action)
            self.assertEqual(report["batches"], [["catalog", "reader"], ["review"]])
            self.assertEqual(report["ready"], ["catalog", "reader"])
            self.assertEqual(report["tasks"][1]["status"], "waiting")
        self.check("--dry-run")
        self.assertEqual(self.calls, [])
        self.assertFalse(self.state.exists())

    def test_detached_batch_and_fresh_milestone_leave_input_and_index_intact(self):
        # Both branches share a newer intermediate commit and each removes
        # the other file. Only a merge from the declared base keeps both.
        folder = self.root / "tool"
        folder.mkdir()
        for name in ("catalog", "reader"):
            (folder / f"{name}.py").write_text("# synthetic\n", encoding="utf-8")
        git(self.root, "add", "tool")
        git(self.root, "commit", "-qm", "common")
        common = git(self.root, "rev-parse", "HEAD")
        for keep, remove in (("catalog", "reader"), ("reader", "catalog")):
            git(self.root, "checkout", "-q", "--detach", common)
            git(self.root, "rm", "-q", "--", f"tool/{remove}.py")
            git(self.root, "commit", "-qm", "keep " + keep)
            row = self.task(keep, pinned=False)
            row["head"] = git(self.root, "rev-parse", "HEAD")
            git(self.root, "branch", "task-" + keep)
        first = self.queue["tasks"][0]
        self.task("review", parent=first["head"], after=("catalog",))
        old = (self.root / ".git/index").read_bytes()
        before = git(self.root, "show-ref")
        def unrelated_workspace(_, report):
            if len(self.calls) == 1:
                code = workspaces.main(["create", "--name", "observer", "--feature", "tooling",
                                        "--scope", "docs/observer.md", "--json"])
                self.assertEqual(code, 0)
            self.assertNotIn("NEXTREADER_SERVER", os.environ)
            self.assertNotIn("ANDROID_SERIAL", os.environ)

        def inject(*args):
            with redirect_stdout(io.StringIO()):
                unrelated_workspace(*args)

        self.inject = inject
        with patch.dict(os.environ, {"NEXTREADER_SERVER": "private", "ANDROID_SERIAL": "private"}):
            result = self.check("--level", "milestone")
            self.assertEqual(os.environ["NEXTREADER_SERVER"], "private")
        self.assertEqual(result["status"], "passed")
        self.assertEqual([row[1] for row in self.calls], ["feature", "feature", "milestone"])
        self.assertEqual(self.calls[0][2], ("tool/catalog.py", "tool/reader.py"))
        self.assertEqual(self.calls[-1][2], ("tool/catalog.py", "tool/reader.py", "tool/review.py"))
        self.assertEqual(self.calls[-1][3], self.calls[-2][3])
        self.assertEqual(self.calls[-1][3], result["attempts"][-1]["evidence"]["revision"])
        self.assertEqual(git(self.root, "rev-parse", "HEAD"), self.base)
        self.assertEqual(git(self.root, "show-ref"), before)
        self.assertEqual((self.root / ".git/index").read_bytes(), old)
        self.assertFalse((self.root / "tool/catalog.py").exists())
        self.assertFalse(any(row[0].exists() for row in self.calls))
        self.assertTrue(self.call("status")["lastRun"]["matches"])
        first["feature"] = "cli"
        self.assertFalse(self.call("status")["lastRun"]["matches"])

    def test_dirty_inputs_and_wrong_base_block_execution_without_discarding_work(self):
        first = self.task("catalog")
        other = self.root / "private.txt"
        other.write_text("sensitive-example", encoding="utf-8")
        self.assertEqual(self.check(expected=1)["status"], "stale")
        self.assertEqual(other.read_text(encoding="utf-8"), "sensitive-example")
        other.unlink()
        self.queue["base"] = first["head"]
        self.assertEqual(self.check(expected=1)["status"], "stale")
        self.assertFalse(self.calls)

    def test_an_edit_during_verification_invalidates_every_candidate_pass(self):
        self.task("one")
        self.task("two", after=("one",))
        self.inject = lambda _, report: (self.root / "independent.txt").write_text("new")
        result = self.check(expected=1)
        self.assertEqual(result["status"], "stale")
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(result["integrated"], [])
        self.assertFalse(result["source"]["unchanged"])
        self.assertTrue((self.root / "independent.txt").exists())

    def test_overlap_shared_contract_and_out_of_scope_heads_do_not_block_other_scopes(self):
        self.task("left", path="tool/shared/a.py")["scopes"] = ["tool/shared"]
        self.task("right", path="tool/shared/b.py")
        self.task("unowned")["scopes"] = ["tool/elsewhere.py"]
        self.task("contract", path="engine/src/api.rs")
        self.task("schema", path="engine/src/data/docs/v25.sql")["scopes"] = ["engine/src/data/docs"]
        self.task("good")
        report = self.check(expected=1)
        self.assertEqual(report["integrated"], ["good"])
        self.assertEqual(self.calls[0][2], ("tool/good.py",))
        self.assertEqual([row.get("issue") for row in report["tasks"]], [
            "overlap", "overlap", "outOfScope", "coordinatorRequired", "coordinatorRequired", None,
        ])

    def test_reservations_need_exact_ownership_and_do_not_claim_success_without_a_head(self):
        row = self.task("editing", pinned=False)
        row["workspace"] = "writer"
        with redirect_stdout(io.StringIO()):
            code = workspaces.main(["create", "--name", "writer", "--feature", "tooling",
                                    "--scope", "tool/editing.py", "--json"])
        self.assertEqual(code, 0)
        self.assertEqual(self.call()["tasks"][0]["status"], "reserved")
        self.assertNotEqual(self.check(expected=1)["status"], "passed")
        row["scopes"] = ["tool/another.py"]
        self.assertEqual(self.call()["tasks"][0]["issue"], "reservation")
        self.assertFalse(self.calls)

    def test_malformed_manifests_do_not_report_private_values_or_run_commands(self):
        task = self.task("editing")
        valid = dict(task)
        for modification in [
            {"head": "-c"}, {"id": "../escape"}, {"owner": "sensitive-example"},
            {"scopes": ["../outside"]}, {"scopes": ["engine/src/frb_generated.rs"]},
            {"command": "sensitive-example"}, {"dependsOn": ["missing"]},
            {"dependsOn": ["editing"]}, {"feature": "--full"},
        ]:
            with self.subTest(field=next(iter(modification))):
                self.queue["tasks"] = [{**valid, **modification}]
                self.call(expected=2)
        self.path.write_text('{"id":"sensitive-example","id":"again"}', encoding="utf-8")
        self.call(expected=2, save=False)
        self.assertFalse(self.calls)
        self.assertFalse(self.state.exists())

    def test_busy_or_foreign_queue_state_is_never_replaced(self):
        self.task("one")
        self.state.mkdir()
        with lease(self.state / "queue.lock"):
            self.check(expected=2)
        file = self.state / "reader.json"
        file.write_text("sensitive-example", encoding="utf-8")
        self.check(expected=2)
        self.assertEqual(file.read_text(encoding="utf-8"), "sensitive-example")
        self.assertFalse(self.calls)


class PolicyTests(unittest.TestCase):
    def validate(self, change=None, level="feature"):
        stamp = InputSnapshot("a" * 40, "b" * 64, "c" * 64, True)
        evidence = stamp.report(stamp)
        result = {"id": "test", "elapsedMs": 1, "status": "passed", "exitCode": 0}
        plan = {"level": level, "checks": [{"id": "test"}], "results": [result],
                "elapsedMs": 1, "recipeDigest": "d" * 64}
        doc = {"schemaVersion": 1, "status": "passed", "evidence": evidence.copy(), "plans": [plan]}
        if change:
            change(doc)
        return queue._validate(doc, ["test"], evidence, level, "d" * 64)["status"]

    def test_unsafe_git_tree_entries_are_refused_before_checkout(self):
        for tree in (
            "120000 blob abc 4\tlink\0",
            "160000 commit abc -\tplugin\0",
            "100644 blob abc 1\titem\0" "100644 blob abc 1\tITEM\0",
            "100644 blob abc 1\ttool/../key\0",
            "100644 blob abc 1\taux.txt\0",
            "100644 blob abc 999999999\tlarge\0",
        ):
            with self.subTest(tree=tree), patch.object(candidate, "_git", return_value=tree):
                with self.assertRaises(candidate.CandidateError):
                    candidate._safe_tree(None, None)

    def test_failure_reports_expose_only_reviewed_ids(self):
        stamp = InputSnapshot("a" * 40, "b" * 64, "c" * 64, True)
        evidence = stamp.report(stamp)
        result = {"id": "test", "elapsedMs": 1, "status": "failed", "hint": "sensitive-example"}
        plan = {"level": "feature", "checks": [{"id": "test"}], "results": [result],
                "elapsedMs": 3, "recipeDigest": "d" * 64}
        doc = {"schemaVersion": 1, "status": "failed", "evidence": evidence, "plans": [plan]}
        response = queue._validate(doc, ["test"], evidence, "feature", "d" * 64)
        self.assertEqual(response["status"], "failed")
        self.assertEqual(response["elapsedMs"], 3)
        self.assertEqual(response["failedChecks"], ["test"])
        self.assertNotIn("sensitive-example", json.dumps(response))

    def test_incomplete_or_stale_reports_are_never_valid_evidence(self):
        self.assertEqual(self.validate(), "passed")
        for change in [
            lambda doc: doc["evidence"].update(revision="0" * 40),
            lambda doc: doc["evidence"].update(environmentDigest="a" * 64),
            lambda doc: doc["evidence"].update(unchanged=False),
            lambda doc: doc["evidence"].update(clean=False),
            lambda doc: doc["evidence"].update(unchanged=1),
            lambda doc: doc["evidence"].update(version=True),
            lambda doc: doc["plans"][0]["results"].pop(),
            lambda doc: doc["plans"][0].update(elapsedMs=True),
            lambda doc: doc["plans"][0].update(elapsedMs=-2),
            lambda doc: doc["plans"][0]["results"][0].update(exitCode=1),
            lambda doc: doc["plans"][0].update(recipeDigest="e" * 64),
            lambda doc: doc["plans"][0]["results"][0].update(status="skipped"),
            lambda doc: doc["plans"][0]["results"][0].update(elapsedMs=-2),
            lambda doc: doc["plans"][0]["checks"][0].update(id="unplanned"),
        ]:
            with self.subTest(change=change):
                self.assertEqual(self.validate(change), "invalidEvidence")

    def test_complete_plan_never_accepts_reused_checks(self):
        def reuse(doc):
            doc["plans"][0]["results"][0]["reused"] = True

        self.assertEqual(self.validate(reuse), "passed")
        for level in ("milestone", "release"):
            self.assertEqual(self.validate(reuse, level), "invalidEvidence")

    def evaluate(self, deps, fails):
        tasks = {key: {"head": key, "base": "base", "status": "ready", "dependsOn": after}
                 for key, after in deps.items()}
        report = {"base": "base", "integrated": [], "batches": list(queue._waves(tasks)),
                  "attempts": []}

        class Attempts(queue._Run):
            def attempt(self, revision, keys, level):
                selected = [*self.passed, *keys]
                report["attempts"].append(selected)
                return "failed" if fails(selected) else "passed"

        class Commits:
            @staticmethod
            def merge(accepted, head, base):
                return head

        runner = Attempts(Commits(), report, tasks, lambda: None)
        report["status"] = runner.verify("feature")
        report["states"] = {key: task["status"] for key, task in tasks.items()}
        return report

    def test_a_failed_group_is_partitioned_and_the_healthy_work_still_integrates(self):
        result = self.evaluate({"alpha": [], "bad": [], "gamma": [], "dependent": ["bad"],
                                "later": ["alpha"]}, lambda tasks: "bad" in tasks)
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["states"], {"alpha": "passed", "bad": "failed", "gamma": "passed",
                                            "dependent": "blocked", "later": "passed"})
        self.assertEqual(result["integrated"], ["alpha", "gamma", "later"])
        self.assertEqual(result["attempts"][-1], result["integrated"])

    def test_interaction_failure_never_claims_an_unverified_union(self):
        report = self.evaluate({"one": [], "two": []}, lambda group: len(group) > 1)
        self.assertEqual(report["status"], "partial")
        self.assertEqual(report["integrated"], ["one"])
        self.assertEqual(report["attempts"][-1], ["one", "two"])


if __name__ == "__main__":
    unittest.main()
