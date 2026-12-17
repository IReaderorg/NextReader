import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/browse_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'orders_test.dart' show edition, OrderedShelf;
import 'registry.dart' show MemoryStore;

class _Catalog extends OrderedShelf {
  @override
  Future<BookDetails> details(Source s, RemoteBook b) async => (
    book: b,
    summary: 'Coast',
    chapters: [(url: b.url.resolve('/one'), title: 'Opening')],
  );
}

void main() {
  testWidgets(
    'IReader listings, viewport pagination, quick save, layout persistence and submission-only search',
    (tester) async {
      tester.view.physicalSize = const Size(355, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(prefs);
      addTearDown(settings.dispose);
      final registry = SourceRegistry(MemoryStore());
      final source = edition();
      await registry.install([source], null);
      final catalog = _Catalog();
      final library = PreviewLibrary(empty: true);
      final downloads = SourceLibrary(
        library,
        registry,
        catalog,
        QueuePreferences(null),
      );
      addTearDown(downloads.dispose);
      int saves = 0;
      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: ReadingScope(
            preferences: settings,
            child: MaterialApp(
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: BrowsePage(
                sources: [source],
                onSave: (s, d, c) async {
                  await downloads.save(s, d, c);
                  saves++;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('popular 1'), findsWidgets);
      expect(catalog.calls, ['popular 1', 'popular 2', 'popular 3']);
      await tester.tap(find.text('Latest'));
      await tester.pumpAndSettle();
      expect(find.text('latest 1'), findsWidgets);
      expect(find.text('popular 1'), findsNothing);
      await tester.longPress(find.byType(BookTile).first);
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect((await library.books()).single.title, 'latest 1');
      await tester.tap(find.byTooltip('Layout'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is CheckedPopupMenuItem<ShelfLayout> &&
              w.value == ShelfLayout.list,
        ),
      );
      await tester.pumpAndSettle();
      expect(ReadingPreferences(prefs).browseLayout, ShelfLayout.list);
      expect(settings.layout, ShelfLayout.compact);
      expect(
        tester.widget<BookTile>(find.byType(BookTile).first).layout,
        ShelfLayout.list,
      );
      await tester.tap(find.byTooltip('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'streams');
      await tester.pump();
      expect(catalog.calls.where((e) => e.contains('query')), isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Found streams'), findsWidgets);
      await tester.tap(find.byTooltip('Close search'));
      await tester.pumpAndSettle();
      expect(find.text('latest 1'), findsWidgets);
      expect(tester.takeException(), isNull);
      await registry.enable(source.id, false);
      await tester.pumpAndSettle();
      expect(find.byType(BookTile), findsNothing);
    },
  );
}
