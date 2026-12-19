"""Exercise the incremental guard without touching the developer's checkout."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest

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
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "--quiet")
        self.screen = self.root / SCREEN
        self.screen.parent.mkdir(parents=True)
        self.screen.write_text("Text('Old label');\n", encoding="utf-8")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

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


if __name__ == "__main__":
    unittest.main()
