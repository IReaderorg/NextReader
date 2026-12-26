import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/linked_library.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../downloads/source_library_test.dart' show TestCatalog;
import 'fixtures.dart';

class _Migrated extends ChapterLibrary {
  final catalog = TestCatalog();
  final removals = <List<Uri>>[];
  @override
  Future<LinkedBook?> linkedBook(int id) async => LinkedBook(
    sourceId: 'shelf',
    details: catalog.current,
    revision: 4,
    ordinals: [1, 2],
  );
  @override
  Future<int> evictLinked(int id, int revision, List<Uri> urls) async {
    expect(revision, 4);
    removals.add(urls);
    return urls.length;
  }
}

void main() {
  testWidgets(
    'a mixed selection can remove only the still-mapped offline chapter',
    (tester) async {
      final library = _Migrated();
      final book = await library.saveBook('Synthetic', 'Author', [
        (title: 'Local only', text: 'Retain'),
        (title: 'Online only', text: ''),
        (title: 'Mapped', text: 'Remove'),
      ]);
      await openBook(tester, library, book);
      await press(tester, find.text('Local only'), hold: true);
      expect(find.byTooltip('Delete Content'), findsNothing);
      final remove = find.byKey(const ValueKey(ChapterAction.remove));
      expect(remove, findsNothing);
      await press(tester, find.byTooltip('Select All'));
      final label = tester.element(remove).l10n.bookFlowSelectedRemoval(1, 3);
      expect(tester.widget<IconButton>(remove).tooltip, label);
      await press(tester, find.byTooltip(label));
      expect(library.removals, isEmpty);
      await press(tester, find.text('Cancel'));
      expect(library.removals, isEmpty);
      await press(tester, find.byTooltip(label));
      await press(tester, find.text('Remove'));
      expect(library.removals.single, [library.catalog.chapters.last.url]);
      expect((await library.read(book.id, 0)).text, 'Retain');
    },
  );

  testWidgets(
    'batch failure leaves selection available for retry and back dismisses it',
    (tester) async {
      final library = ChapterLibrary()..fail = true;
      final book = await library.saveBook('Synthetic', 'Author', [
        (title: 'Opening', text: 'Keep'),
      ]);
      await openBook(
        tester,
        library,
        book,
        size: const Size(320, 1050),
        scale: 1.6,
        rtl: true,
      );
      await tester.dragUntilVisible(
        find.text('Opening'),
        find.byType(CustomScrollView).first,
        const Offset(0, -300),
      );
      await press(tester, find.text('Opening'), hold: true);
      await press(tester, find.byTooltip('Mark as read'));
      expect(library.edits, hasLength(1));
      expect(find.byTooltip('Select All'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Select All'), findsNothing);
      expect(find.text('Opening'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
