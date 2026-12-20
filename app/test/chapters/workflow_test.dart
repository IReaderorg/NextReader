import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/domain/registry.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../sources/fixtures.dart';
import 'fixtures.dart';

void main() {
  for (final rtl in [false, true]) {
    testWidgets(
      'the last search result and download stay clear of Read (RTL $rtl)',
      (tester) async {
        final library = ChapterLibrary();
        final registry = SourceRegistry(Store());
        await registry.install([testSource], null);
        final catalog = TestCatalog()..release.complete();
        final store = QueueProbe();
        final service = SourceLibrary(library, registry, catalog, store);
        final book = await service.save(testSource, catalog.current, []);
        await openBook(
          tester,
          library,
          book,
          service: service,
          size: const Size(320, 720),
          scale: rtl ? 1.6 : 1,
          rtl: rtl,
          viewInsets: EdgeInsets.only(bottom: rtl ? 164 : 0),
        );
        await press(tester, find.byTooltip('Search chapters'));
        await tester.enterText(find.byType(TextField), 'umm');
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ChapterList), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(find.text('Summer').hitTestable(), findsOneWidget);
        final download = find.byTooltip('Download');
        expect(download, findsOneWidget);
        expect(download.hitTestable(), findsOneWidget);
        await tester.tap(download);
        await tester.pumpAndSettle();
        expect(store.adds.single.$2, [1]);
        expect(catalog.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'select all and invert stay scoped to search and edit original ordinals',
    (tester) async {
      final library = ChapterLibrary();
      final book = await library.saveBook('Synthetic', 'Author', [
        for (final title in ['Intro', 'River I', 'Interlude', 'River II'])
          (title: title, text: 'Keep'),
      ]);
      await openBook(tester, library, book);
      await press(tester, find.byTooltip('Search chapters'));
      await tester.enterText(find.byType(TextField), 'River');
      await tester.pumpAndSettle();
      await press(tester, find.text('River I'), hold: true);
      await press(tester, find.byTooltip('Invert Selection'));
      await press(tester, find.byTooltip('Mark as read'));
      expect(library.edits.single.indices, [3]);
      await press(tester, find.text('River II'), hold: true);
      await press(tester, find.byTooltip('Select All'));
      await press(tester, find.byTooltip('Mark as unread'));
      expect(library.edits.last.indices, [1, 3]);
      expect(library.edits.last.read, isFalse);
    },
  );

  testWidgets(
    'the linked queue receives only chapters in the chosen one-based range',
    (tester) async {
      final library = ChapterLibrary();
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final catalog = TestCatalog()..release.complete();
      final store = QueueProbe();
      final service = SourceLibrary(library, registry, catalog, store);
      final book = await service.save(source, catalog.current, []);
      await openBook(tester, library, book, service: service);
      await press(tester, find.byTooltip('Download chapters'));
      await press(tester, find.text('Download Chapter Range'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, '2');
      await tester.enterText(fields.last, '2');
      await tester.pumpAndSettle();
      await press(tester, find.text('Download'));
      await tester.pumpAndSettle();
      expect(store.adds.single.$1, book.id);
      expect(store.adds.single.$2, [1]);
      expect(catalog.calls, isEmpty);
    },
  );
}
