"""Exercise the incremental guard without touching the developer's checkout."""
from collections import Counter
import contextlib
import io
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import time
import unittest
from unittest.mock import patch

import architecture
from architecture import check, findings


SCREEN = "app/lib/features/books/presentation/shelf.dart"
DOMAIN = "app/lib/features/books/domain/book.dart"


class DartTests(unittest.TestCase):
    def test_direct_ui_copy_and_accessibility_including_wrapped_controls(self):
        code = """
          const Text(
            'Read chapter'
          );
          ui.SelectableText("الفصل");
          TextSpan(text: 'Book $number');
          IconButton(tooltip: 'Delete');
          Semantics(label: 'Go back');
          Tooltip(message: 'Open');
          InputDecoration(hintText: 'Find', errorText: 'No match');
          ActionTile(title: 'Downloads');
        """
        self.assertEqual([p.line for p in findings(SCREEN, code)],
                         [3, 5, 6, 7, 8, 9, 10, 10, 11])

    def test_localization_data_and_commented_code_are_not_ui_copy(self):
        code = r"""
          // Text('Not active')
          /* import 'dart:io'; /* a nested comment */ Text('Old label'); */
          import 'package:material_ui/material_ui.dart';
          import 'package:nextreader/features/books/domain/book.dart';
          const example = "Text('documentation')";
          Text(context.l10n.library);
          Text(AppStrings.lookup(context).bookTitle('id'));
          Text(book.title);
          Text('${book.title} · ${context.l10n.count(n)}');
          Text('${context.l10n.value("key")}');
          Text('…');
          IconButton(tooltip: context.l10n.edit);
          EmptyPanel(title: book.title, message: strings.description);
          final row = (title: 'source field', label: 'raw data');
          log('test', message: 'not a tooltip');
        """
        self.assertEqual(findings(SCREEN, code), [])

    def test_conditional_exports_platform_and_vendor_boundaries(self):
        code = """
          import 'dart:io';
          export 'fake.dart'
            if (dart.library.io) 'package:http/http.dart';
          import '../../../bridge/generated/api.dart' as api;
          import 'package:nextreader/bridge/wire.dart';
          import '../data/concrete_store.dart';
          import 'package:some_new_sdk/io.dart';
        """
        self.assertEqual(len(findings(SCREEN, code)), 6)
        self.assertEqual(len(findings("app/lib/features/a/list_page.dart", code)), 6)
        self.assertEqual(findings("app/lib/features/books/data/client.dart", code), [])
        self.assertEqual(len(findings(DOMAIN, "import 'package:flutter/widgets.dart';")), 1)
        self.assertEqual(findings(DOMAIN, "import 'dart:async'; import 'author.dart';"), [])

    def test_raw_triple_quotes_and_escaped_apostrophes(self):
        code = r"""Text('Don\'t close'); Text(r'Plain text'); Text('''two
        lines''');"""
        self.assertEqual(len(findings(SCREEN, code)), 3)

    def test_widget_outside_presentation_and_localized_fallbacks(self):
        code = """
          import '../../bridge/generated/api.dart';
          class Entry extends StatelessWidget {
            Widget build(BuildContext context) => Text(
              mode == 'ui-mode' ? context.l10n.title : 'Untitled',
            );
          }
        """
        self.assertEqual(len(findings("app/lib/features/books/entry.dart", code)), 2)
        self.assertEqual(findings(SCREEN, "Text(mode == 'key' ? book.title : book.author);"), [])

    def test_project_controls_and_conditional_hints(self):
        code = """
          HomeToolbar('Options');
          SectionHeader('Library');
          notify(context, 'Saved');
          InputDecoration(hintText: ready ? 'Find' : 'Please wait');
          Text(title ?? 'Fallback');
          Text(strings.lookup('internal-key'));
        """
        self.assertEqual(len(findings(SCREEN, code)), 6)


class HistoryTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(self.cleanup, directory)
        self.root = Path(directory.name)
        self.git("init", "--quiet")
        self.screen = self.root / SCREEN
        self.screen.parent.mkdir(parents=True)
        self.screen.write_text("Text('Old label');\n", encoding="utf-8")

    @staticmethod
    def cleanup(directory):
        # Windows can briefly retain directory handles after Git exits.
        for delay in (0.03, 0.06, 0.12, 0.24):
            try:
                directory.cleanup()
                return
            except PermissionError as error:
                if getattr(error, "winerror", None) not in (5, 32):
                    raise
                time.sleep(delay)
        directory.cleanup()

    def git(self, *args):
        from contract_audit.sources import git
        return git(self.root, "-c", "core.autocrlf=false", *args).decode().strip()

    def test_untracked_files_without_history_and_excluded_generated_paths(self):
        generated = self.root / "app/lib/bridge/generated/presentation/page.dart"
        generated.parent.mkdir(parents=True)
        generated.write_bytes(b"\xff")
        self.assertEqual(len(check(self.root, "HEAD")), 1)
        self.git("add", ".")
        self.assertEqual(len(check(self.root, "0" * 40)), 1)
        base = self.git("write-tree")
        generated.write_bytes(b"\xff\xfe")
        self.assertEqual(check(self.root, base), [])

    def test_reformatting_does_not_reintroduce_an_old_label(self):
        self.git("add", ".")
        base = self.git("write-tree")
        self.screen.write_text('Text(\n  "Old label",\n);\n', encoding="utf-8")
        self.assertEqual(check(self.root, base), [])
        self.screen.write_text('Text(\n  "New label",\n);\n', encoding="utf-8")
        self.assertEqual(len(check(self.root, base)), 1)

    def test_rename_and_formatting_do_not_hide_a_second_identical_label(self):
        self.git("add", ".")
        base = self.git("write-tree")
        renamed = self.screen.with_name("renamed.dart")
        self.git("mv", SCREEN, renamed.relative_to(self.root).as_posix())
        self.assertEqual(check(self.root, base), [])
        renamed.write_text("\nText('Old label');\nText('Old label');\n", encoding="utf-8")
        self.assertEqual(len(check(self.root, base)), 1)
        self.screen.write_text("Text('New field');", encoding="utf-8")
        self.assertEqual(len(check(self.root, base)), 2)

    def test_missing_explicit_comparison_base_fails_closed(self):
        with self.assertRaises(ValueError):
            check(self.root, "1234abcd")

    def test_moving_adapter_into_presentation_creates_a_violation(self):
        self.screen.write_text("import 'dart:io';\n", encoding="utf-8")
        adapter = self.root / "app/lib/features/books/data/reader.dart"
        adapter.parent.mkdir()
        self.screen.rename(adapter)
        self.git("add", ".")
        base = self.git("write-tree")
        self.git("mv", adapter.relative_to(self.root).as_posix(), SCREEN)
        self.assertEqual(len(check(self.root, base)), 1)

    def make(self, path, source):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(source, encoding="utf-8")
        return file

    def snapshot(self):
        self.git("add", ".")
        return self.git("write-tree")

    def test_existing_new_and_resolved_issues_are_distinct_and_redacted(self):
        self.make(DOMAIN, "import 'dart:io';\n")
        base = self.snapshot()
        self.make(DOMAIN, "class Pure {}")
        self.screen.write_text("Text('Old label'); Text('private material');", encoding="utf-8")
        result = architecture.report(self.root, "report", base)
        self.assertEqual(result["version"], 1)
        self.assertEqual(result["summary"]["new"], 1)
        self.assertEqual(result["summary"]["existing"], 1)
        self.assertEqual(result["summary"]["resolved"], 1)
        self.assertEqual({row["status"] for row in result["findings"]},
                         {"new", "existing", "resolved"})
        self.assertNotIn("private material", json.dumps(result))
        self.assertNotIn(self.root.name, json.dumps(result))
        self.assertEqual(result, architecture.report(self.root, "report", base))

    def test_layers_and_processing_in_flutter_and_rust_without_log_matches(self):
        base = self.snapshot()
        self.make("app/lib/features/books/data/client.dart",
                  "import 'package:http/http.dart'; import '../presentation/shelf.dart';")
        self.make("app/lib/features/books/presentation/another.dart",
                  "import 'dart:convert'; final result = jsonDecode(body);")
        self.make("engine/src/domain/book.rs", r'''
            //! use rusqlite::Connection;
            /* use std::fs; /* use reqwest::Client; */ */
            const SAMPLE: &str = r#"use rusqlite::Connection; crate::data::x();"#;
            use std::{fmt,net::TcpStream};
            use crate::{domain::Book,data::store};
            use rusqlite::{Connection as Store, params};
            #[cfg(test)] mod tests { use std::fs; }
        ''')
        result = architecture.report(self.root, "check", base)
        rules = Counter(item["rule"] for item in result["findings"])
        self.assertFalse(result["ok"])
        self.assertEqual(rules["rust.domain"], 3)
        self.assertEqual(rules["dart.network"], 1)
        self.assertEqual(rules["dart.boundary"], 1)
        self.assertEqual(rules["dart.processing"], 1)

    def test_preview_fixture_generated_and_test_code_stay_out_of_production(self):
        base = self.snapshot()
        for path in ["app/lib/preview.dart", "app/lib/playground/sample.dart",
                     "app/lib/bridge/presentation/page.dart", "app/lib/features/x/foo.g.dart",
                     "engine/src/generated/demo.rs", "engine/src/domain/tests/unit.rs",
                     "engine/source_examples/synthetic/src/lib.rs", "engine/target/debug/tmp.rs"]:
            self.make(path, "Text('private material'); use rusqlite::Connection;")
        self.make("app/lib/features/x/presentation/backup_preview.dart", "Text('Real action');")
        result = architecture.report(self.root, "check", base)
        self.assertEqual([row["rule"] for row in result["findings"]], ["dart.uiLiteral"])
        self.assertFalse(architecture.allowed("engine/src/frb_generated.rs"))
        self.assertFalse(architecture.allowed("app/lib/bridge/generated/frb_generated.io.dart"))

    def test_removed_catalog_key_and_invalid_placeholders(self):
        strings = "app/lib/l10n/books_strings.dart"
        catalog = "tool/l10n/nextreader/books.json"
        self.make(strings, "String get read => _text('books.read', 'Read');")
        self.make(catalog, '{"books.read":{"en":"Read","es":"Leer"}}')
        base = self.snapshot()
        self.make(catalog, '{"books.page":{"en":"Page {0}","es":"Página"}}')
        result = architecture.report(self.root, "check", base)
        self.assertEqual({row["rule"] for row in result["findings"]},
                         {"localization.missing", "localization.invalid"})
        (self.root / catalog).unlink()
        self.assertEqual(architecture.report(self.root, "check", base)["summary"]["blocking"], 1)

    def test_dependency_cycles_are_visible_and_new_cross_feature_edges_need_review(self):
        peer = "app/lib/features/history/presentation/list.dart"
        self.make(peer, "import '../../books/presentation/shelf.dart';")
        base = self.snapshot()
        self.make(SCREEN, "import '../../history/presentation/list.dart'; Text('Old label');")
        result = architecture.report(self.root, "dependencies", base)
        self.assertEqual(result["dependencies"]["cycleCount"], 1)
        self.assertTrue(any(row["source"] == "books" and row["target"] == "history"
                            for row in result["dependencies"]["edges"]))
        self.assertGreater(result["summary"]["new"], 0)
        self.assertEqual(result["summary"]["blocking"], 0)

    def test_production_manifest_cycle_and_frontend_feature_regression(self):
        self.make("engine/Cargo.toml",
                  '[package]\nname="nextreader_engine"\n[dependencies]\nserde="1"\n')
        cli = "engine/cli/Cargo.toml"
        self.make(cli, '[package]\nname="nextreader_cli"\n[dependencies]\n'
                  'nextreader_engine={path="..",default-features=false}\n')
        self.make("app/pubspec.yaml", "dependencies:\n  flutter:\n    sdk: flutter\n")
        base = self.snapshot()
        self.make(cli, '[package]\nname="nextreader_cli"\n[dependencies]\n'
                  'nextreader_engine={path=".."}\n')
        self.make("engine/Cargo.toml", '[package]\nname="nextreader_engine"\n[dependencies]\n'
                  'serde="1"\nnextreader_cli={path="cli"}\n')
        self.make("app/pubspec.yaml", "dependencies:\n  flutter:\n    sdk: flutter\n  vendor_sdk: ^2\n")
        result = architecture.report(self.root, "check", base)
        rules = {row["rule"] for row in result["findings"]}
        self.assertTrue({"cargo.cycle", "cargo.features", "manifest.dependency"} <= rules)
        self.assertFalse(result["ok"])

    def test_migrations_and_historical_backup_identifiers(self):
        schema = "engine/src/data/sqlite.rs"
        sql = "engine/src/data/library.sql"
        backup = "engine/src/data/backup.rs"
        old = 'pub const SCHEMA_VERSION: u32 = 3;\nconst SQL: &str = include_str!("library.sql");\n'
        self.make(schema, old)
        self.make(sql, "CREATE TABLE books(id INTEGER PRIMARY KEY);")
        self.make(backup, r'const MAGIC: &[u8] = b"Demo\x01";')
        base = self.snapshot()
        self.make(sql, "-- comment only\n CREATE TABLE books (id INTEGER PRIMARY KEY);")
        self.assertTrue(architecture.report(self.root, "check", base)["ok"])
        self.make(sql, "CREATE TABLE books(id INTEGER PRIMARY KEY,title TEXT);")
        self.make(backup, r'const MAGIC: &[u8] = b"Demo\x02";')
        result = architecture.report(self.root, "check", base)
        self.assertEqual({item["rule"] for item in result["findings"] if item["severity"]=="error"},
                         {"schema.unchanged","backup.compatibility"})
        self.make(schema, old.replace("= 3", "= 2"))
        self.assertIn("schema.regressed", {item["rule"] for item in
                        architecture.report(self.root, "check", base)["findings"]})

    def test_shared_contract_checker_and_binary_budget_never_echo_payloads(self):
        self.make("engine/src/api.rs", "pub fn public_contract(){}")
        base = self.snapshot()
        artifact = self.make("private-artifact.bin", "content")

        def contracts(root, operation="verify", base=None):
            self.assertEqual(root, self.root)
            self.assertEqual(operation, "verify")
            return {"version":1,"ok":False,"issues":[
                {"path":str(artifact),"code":"contract.stale","severity":"error",
                 "line":3,"message":"private data"}],
                "counts":{"errors":1,"warnings":0}}

        result = architecture.report(self.root, "check", base, artifact=artifact,
                                     max_bytes=3, contracts=contracts)
        self.assertEqual(result["summary"]["blocking"], 2)
        self.assertEqual(result["binary"], {"bytes":7,"maxBytes":3})
        self.assertNotIn("private", json.dumps(result))
        self.assertNotIn(self.root.name, json.dumps(result))

    def test_cli_is_bounded_machine_readable_and_preserves_original_exit_codes(self):
        base = self.snapshot()
        self.make(SCREEN, "\n".join(f"Text('unused secret {i}');" for i in range(600)))
        for command, expected in (([],1), (["check"],1), (["report"],0), (["dependencies"],0)):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = architecture.main([*command, "--base", base, "--json"], root=self.root)
            self.assertEqual(code, expected)
            result = json.loads(output.getvalue())
            self.assertLessEqual(len(result["findings"]), 200)
            self.assertTrue(result["truncated"])
            self.assertNotIn("unused secret", output.getvalue())
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(architecture.main(["--base","missing-private-ref","--json"],
                                               root=self.root), 2)
        self.assertEqual(json.loads(output.getvalue())["error"],"architecture.base")
        self.assertNotIn("missing-private-ref", output.getvalue())

    def test_contract_counts_remain_blocking_if_examples_are_truncated(self):
        def contracts(root, operation="verify", base=None):
            return {"version":1,"ok":False,"issues":[
                {"path":"engine/src/api.rs","code":"contract.advisory","severity":"warning",
                 "line":1, "message":"private"}],
                "counts":{"errors":302,"warnings":4}}
        result = architecture.report(self.root, "check", self.snapshot(), contracts=contracts)
        self.assertFalse(result["ok"])
        self.assertTrue(result["truncated"])
        self.assertEqual(result["summary"]["blocking"], 302)
        self.assertEqual(result["summary"]["new"], 306)
        self.assertLessEqual(len(result["findings"]), 3)

    def test_network_call_in_non_widget_feature_service_and_conditional_import(self):
        base = self.snapshot()
        self.make("app/lib/features/books/library_service.dart",
                  "import 'fake.dart' if (dart.library.io) 'package:dio/dio.dart';")
        self.make("app/lib/features/books/domain/model.dart",
                  "import 'package:http/http.dart';")
        self.make("app/lib/features/books/presentation/details.dart",
                  "import 'package:http/http.dart';")
        result = architecture.report(self.root, "check", base)
        self.assertEqual(result["summary"]["blocking"], 3)
        self.assertEqual({row["rule"] for row in result["findings"]},
                         {"dart.boundary", "dart.network"})

    def test_json_is_bounded_for_dependencies_and_paths_stay_local(self):
        self.make("app/pubspec.yaml", "dependencies:\n  flutter:\n    sdk: flutter\n")
        base = self.snapshot()
        self.make("app/pubspec.yaml", "dependencies:\n" + "".join(
            f"  sdk_{number}: ^1\n" for number in range(250)))
        self.make("app/lib/features/books/presentation/details.dart",
                  "import '../../../../../../private/secrets.dart';")
        result = architecture.report(self.root, "dependencies", base)
        self.assertTrue(result["truncated"])
        deps = result["dependencies"]
        self.assertEqual(deps["edgeCount"], 250)
        self.assertLessEqual(len(deps["edges"]), 200)
        self.assertNotIn("private", json.dumps(result))

    def test_schema_review_on_changed_historical_migration_with_a_version_bump(self):
        sql = "engine/src/data/library.sql"
        schema = "engine/src/data/sqlite.rs"
        old = 'const SCHEMA_VERSION: u32 = 3;\nconst SQL: &str = include_str!("library.sql");\n'
        self.make(schema, old)
        self.make(sql, "CREATE TABLE books(id INTEGER PRIMARY KEY);")
        base = self.snapshot()
        self.make(sql, "create table books(id integer primary key);")
        self.assertTrue(architecture.report(self.root, "check", base)["ok"])
        self.make(sql, "CREATE TABLE books(id INTEGER PRIMARY KEY,title TEXT);")
        self.make(schema, old.replace("= 3", "= 4"))
        result = architecture.report(self.root, "check", base)
        self.assertTrue(result["ok"])
        self.assertEqual([row["rule"] for row in result["findings"]], ["schema.history"])

    def test_bad_translation_does_not_invent_missing_keys_for_valid_messages(self):
        catalog = "tool/l10n/nextreader/books.json"
        self.make("app/lib/l10n/books_strings.dart",
                  "String get read => _text('books.read', 'Read');")
        self.make(catalog, '{"books.read":{"en":"Read"}}')
        base = self.snapshot()
        self.make(catalog, '{"books.page":{"en":"Page {0}","es":"Página"},'
                           '"books.read":{"en":"Read"}}')
        result = architecture.report(self.root, "check", base)
        self.assertEqual([row["rule"] for row in result["findings"]], ["localization.invalid"])

    def test_reverse_engine_dependency_is_blocked_without_needing_a_cycle(self):
        self.make("engine/Cargo.toml", '[package]\nname="nextreader_engine"\n')
        base = self.snapshot()
        self.make("engine/Cargo.toml", '[package]\nname="nextreader_engine"\n'
                  '[target.\'cfg(windows)\'.dependencies]\n'
                  'front={package="nextreader_server",path="./server"}\n')
        result = architecture.report(self.root, "check", base)
        self.assertEqual({row["rule"] for row in result["findings"]},
                         {"manifest.dependency", "cargo.direction"})
        self.assertFalse(result["ok"])

    def test_report_per_rule_counts_cover_hidden_rows(self):
        self.make(SCREEN, "\n".join(f"Text('Old {i}');" for i in range(240)))
        base = self.snapshot()
        self.make(DOMAIN, "import 'dart:io';\n")
        result = architecture.report(self.root, "report", base)
        self.assertTrue(result["truncated"])
        counts = {row["rule"]: row for row in result["rules"]}
        self.assertEqual(counts["dart.boundary"]["blocking"], 1)
        self.assertEqual(counts["dart.uiLiteral"]["existing"], 240)
        self.assertEqual(len(result["findings"]), 200)

    def test_selected_repository_ignores_callers_git_overrides(self):
        base = self.snapshot()
        self.make(SCREEN, "Text('unexpected label');")
        with patch.dict(os.environ, {"GIT_DIR": str(self.root / "missing-git"),
                                     "GIT_WORK_TREE": str(self.root.parent)}):
            self.assertEqual(len(check(self.root, base)), 1)
        for ref in ("HEAD@{1}", "HEAD:private", "HEAD..HEAD", "--help", "bad//name"):
            with self.assertRaises(ValueError):
                check(self.root, ref)

    def application(self):
        self.make(SCREEN, "Text(context.l10n.title);")
        self.make("engine/src/api.rs", "pub fn list_books(db: String) -> Result<u32, String> { count(db) }")
        self.make("engine/server/src/rpc.rs", """
pub fn dispatch(method: &str) {
    match method { "list_books" => encode(api::list_books(db())?), _ => Err("denied") }
}
""")
        self.make("app/lib/features/library.dart", "import '../bridge/api_client.dart' as app;\nread() => app.listBooks(db: db);")
        self.make("app/lib/bridge/http/http_api.dart",
                  "Future<int> listBooks({required String db}) async => httpApiClient.call('list_books', {});")
        self.make("app/flutter_rust_bridge.yaml", "rust_input: crate::api")
        self.make("engine/Cargo.toml", '[package]\nname="nextreader_engine"\n[dependencies]\nflutter_rust_bridge="=2.13.0"\n')
        self.make("app/pubspec.yaml", "dependencies:\n  flutter_rust_bridge: 2.13.0\n")
        self.make("tool/gen_http_models.py", "SOURCES = []\nraise AssertionError('private')\n")
        import contracts
        self.make("tool/contract_inputs.json", json.dumps(contracts.metadata(self.root)))

    def test_first_commit_and_missing_or_stale_real_contract_inputs(self):
        self.application()
        self.assertTrue(architecture.report(self.root)["ok"])
        base = self.snapshot()
        self.make("tool/contract_inputs.json", "{}")
        result = architecture.report(self.root, "check", base)
        self.assertIn("contracts.staleStamp", {r["rule"] for r in result["findings"]})
        (self.root / "tool/contract_inputs.json").unlink()
        self.assertFalse(architecture.report(self.root, "check", base)["ok"])
        (self.root / "engine/src/api.rs").unlink()
        result = architecture.report(self.root, "check", base)
        self.assertIn("contracts.apiMissing", {r["rule"] for r in result["findings"]})

    def test_registered_migration_file_is_required_even_after_version_change(self):
        schema = "engine/src/data/sqlite.rs"
        sql = "engine/src/data/library.sql"
        prefix = "pub const SCHEMA_VERSION: u32 = "
        self.make(schema, prefix + '8;\nconst OLD: &str = include_str!("library.sql");')
        self.make(sql, "CREATE TABLE books(id INTEGER PRIMARY KEY);")
        base = self.snapshot()
        (self.root / sql).unlink()
        self.make(schema, prefix + '9;\nconst OLD: &str = include_str!("library.sql");')
        report = architecture.report(self.root, "check", base)
        self.assertFalse(report["ok"])
        self.assertIn("schema.missing", {row["rule"] for row in report["findings"]})

    def test_relative_rust_ingress_and_shared_widget_processing_are_checked(self):
        base = self.snapshot()
        self.make("app/lib/design/shared.dart", "build() => jsonDecode(input);")
        self.make("engine/src/domain/shelf.rs", """
            use super::super::data::repository;
            fn read() { super::super::api::list_books(); }
            #[cfg(test)] mod tests { use super::super::data::fake; }
        """)
        report = architecture.report(self.root, "check", base)
        self.assertEqual(Counter(row["rule"] for row in report["findings"]),
                         Counter({"dart.processing": 1, "rust.domain": 2}))

    def test_git_paths_outside_the_accepted_text_set_cannot_pass_silently(self):
        base = self.snapshot()
        self.make("app/lib/features/books/presentation/space name.dart", "Text('Private text');")
        with self.assertRaises(ValueError):
            architecture.report(self.root, "check", base)

    def checkout(self, operation, *more, expected=0):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = architecture.main([operation, "--json", *more], root=self.root, checkout=True)
        self.assertEqual(code, expected, output.getvalue()[:300])
        body = json.loads(output.getvalue())
        self.assertEqual((body["schemaVersion"], body["command"], body["operation"]),
                         (1, "architecture", operation))
        self.assertNotIn("private", output.getvalue())
        self.assertNotIn(self.root.name, output.getvalue())
        return body

    def test_checkout_reports_closed_counts_and_approved_workspace_edges(self):
        self.make("engine/Cargo.toml", '[package]\nname="nextreader_engine"\n[dependencies]\nprivate_vendor="1"\n')
        self.make("engine/server/Cargo.toml", '[package]\nname="nextreader_server"\n[dependencies]\nnextreader_engine={path=".."}\n')
        self.make("app/pubspec.yaml", "dependencies:\n  private_widget: ^1\n")
        self.make("app/lib/features/private/presentation/example.dart", "import '../../books/presentation/shelf.dart';")
        base = self.snapshot()
        self.make(SCREEN, "Text('private material');")
        failed = self.checkout("check", "--base", base, expected=1)
        self.assertEqual(failed["status"], "failed")
        self.assertEqual(failed["summary"]["blocking"], 1)
        self.assertNotIn("dependencies", failed)
        self.assertNotIn("findings", failed)
        self.assertEqual(failed["rules"]["dart.uiLiteral"]["resolved"], 1)
        for op in ("report", "dependencies"):
            result = self.checkout(op, "--base", base)
            self.assertEqual(result["summary"], failed["summary"])
            deps = result["dependencies"]
            self.assertEqual(deps["workspace"], [{"source":"nextreader_server","target":"nextreader_engine"}])
            self.assertEqual((deps["cargoEdges"],deps["pubEdges"],deps["featureEdges"]),(2,1,1))
        for args in (("--base", "private-unknown"), ("--base", "0"*40),
                     ("--artifact", "private", "--max-bytes", "20")):
            self.assertEqual(self.checkout("check", *args, expected=2)["status"], "invalid")

    def test_api_and_single_file_domain_do_not_acquire_database_clients(self):
        base = self.snapshot()
        self.make("engine/src/domain.rs", "extern crate rusqlite as sqlite;")
        self.make("engine/src/api.rs", "use rusqlite::Connection;")

        def contracts(root, operation="verify", base=None):
            return {"version": 1, "ok": True, "counts": {"errors": 0, "warnings": 0}, "issues": []}

        report = architecture.report(self.root, "check", base, contracts=contracts)
        self.assertEqual(Counter(row["rule"] for row in report["findings"]),
                         Counter({"rust.domain": 1, "rust.database": 1}))

    def test_checkout_projection_retains_totals_when_rules_are_truncated(self):
        def contracts(root, operation="verify", base=None):
            return {"version": 1, "ok": False, "counts": {"errors": 70, "warnings": 0},
                    "issues": [{"path": "engine/src/api.rs", "line": 1, "severity": "error",
                                "code": f"contracts.case{index}"} for index in range(70)]}

        data = architecture.report(self.root, "check", self.snapshot(), contracts=contracts)
        result = architecture.checkout_result(data)
        self.assertTrue(data["truncated"])
        self.assertEqual(result["summary"]["blocking"], 70)
        self.assertEqual(result["rules"]["contracts"]["blocking"], 64)
        self.assertEqual(result["rules"]["other"]["blocking"], 6)
        self.assertNotIn("case", json.dumps(result))


if __name__ == "__main__":
    unittest.main()
