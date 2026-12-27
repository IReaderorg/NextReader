import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/downloads/domain/linked_library.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_drawer.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../sources/fixtures.dart';

class _Stored extends PreviewLibrary implements ChapterHeadingReader {
  _Stored() : super(empty: true);

  bool mapped = true;
  final writes = <int>[];
  Completer<void>? waiting;

  @override
  Future<ChapterInfo?> readHeading(int bookId, int index) async {
    if (waiting case final pending?) await pending.future;
    return (await contents(bookId))[index];
  }

  @override
  Future<LinkedBook?> linkedBook(int id) async =>
      mapped ? await super.linkedBook(id) : null;

  @override
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  ) async {
    writes.add(index);
    await super.storeLinked(id, revision, index, url, text);
  }
}

void main() {
  testWidgets(
    'stored turns reach the drawer and reopen from a stale list without a link',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(420, 1220));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Stored();
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = TestCatalog()..release.complete();
      final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(downloads.dispose);
      final book = await downloads.save(testSource, catalog.current, []);
      final rows = List<ChapterInfo>.unmodifiable(
        await library.contents(book.id),
      );
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      var start = 0;
      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: ReadingScope(
            preferences: settings,
            child: localizedFeature(
              Scaffold(
                body: Builder(
                  builder: (context) => FilledButton(
                    onPressed: () => openChapter(
                      context,
                      book: book,
                      library: library,
                      settings: settings,
                      chapters: rows,
                      index: start,
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      String body() =>
          tester.widget<ChapterBody>(find.byType(ChapterBody)).text;
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Open'));
      expect(body(), 'Read Spring');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(body(), 'Read Summer');
      await tapVisible(tester, find.byKey(const Key('reader-chapters')));
      final drawer = tester.widget<ChapterDrawer>(find.byType(ChapterDrawer));
      expect(drawer.chapters.map((row) => row.available), [true, true]);
      expect(rows.map((row) => row.available), [false, false]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      start = 1;
      library.mapped = false;
      final pending = library.waiting = Completer<void>();
      await tester.tap(find.text('Open'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.binding.handlePopRoute();
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsNothing);
      expect(find.text('Open'), findsOneWidget);

      await tapVisible(tester, find.text('Open'));
      expect(body(), 'Read Summer');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(body(), 'Read Spring');
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.infinite, transitions: false),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<ChapterBody>(find.byType(ChapterBody))
            .map((body) => body.text),
        ['Read Spring', 'Read Summer'],
      );
      expect(catalog.calls, ['Spring', 'Summer']);
      expect(library.writes, [0, 1]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );
}
