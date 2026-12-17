import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';
import 'source_library_test.dart' show Store, TestCatalog;

class UnavailableLibrary extends PreviewLibrary {
  UnavailableLibrary() : super(empty: true);
  @override
  Future<List<ChapterInfo>> contents(int id) async => [
    (title: 'One', bookmarked: false, available: false, wasRead: false),
    (title: 'Two', bookmarked: false, available: false, wasRead: false),
  ];
}

void main() {
  testWidgets(
    'an incomplete backup has no source grant and cannot fetch anything',
    (tester) async {
      final library = UnavailableLibrary();
      final book = await library.importBook();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text(book.title).first);
      await tester.pumpAndSettle();
      expect(find.text('No offline chapters'), findsOneWidget);
      expect(find.text('Download all'), findsNothing);
      expect(find.text('Read online'), findsNothing);
    },
  );
  testWidgets(
    'source and library share a book header, synopsis and online chapter reader',
    (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final registry = SourceRegistry(Store());
      final source = decodeSources(sourceJson).sources.single;
      await registry.install([source], null);
      final library = PreviewLibrary(empty: true);
      final catalog = TestCatalog();
      final linked = SourceLibrary(
        library,
        registry,
        catalog,
        QueuePreferences(null),
      );
      addTearDown(linked.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: MaterialApp(
            home: DetailsPage(
              match: (source: source, book: catalog.book),
              onSave: (chosen, details, chapters) async {
                await linked.save(chosen, details, chapters);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Synopsis'), findsOneWidget);
      expect(find.text('Salt.'), findsOneWidget);
      await tester.tap(find.text('Add to library'));
      await tester.pumpAndSettle();
      expect(catalog.calls, isEmpty);
      await tester.pumpWidget(NextReader(library: library, downloads: linked));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Waves').first);
      await tester.pumpAndSettle();
      expect(find.text('Synopsis'), findsOneWidget);
      expect(find.text('Salt.'), findsOneWidget);
      catalog.release.complete();
      await tester.tap(find.text('Start reading'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Read Spring'), findsOneWidget);
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Read Summer'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect((await library.books()).single.downloaded, 2);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('the More tab controls a download after leaving the source', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final registry = SourceRegistry(Store());
    final source = decodeSources(sourceJson).sources.single;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final linked = SourceLibrary(
      library,
      registry,
      catalog,
      QueuePreferences(null),
    );
    addTearDown(linked.dispose);
    final saved = await linked.save(source, catalog.current, catalog.chapters);
    await catalog.started.future;
    await tester.pumpWidget(NextReader(library: library, downloads: linked));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Downloads'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Downloads'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pause').first);
    await tester.pumpAndSettle();
    catalog.release.complete();
    await linked.queue.idle();
    expect(find.textContaining('Paused'), findsWidgets);
    expect((await library.contents(saved.id)).first.available, isFalse);
    await tester.tap(find.byTooltip('Resume').first);
    await tester.pumpAndSettle();
    expect(find.text('No downloads'), findsWidgets);
    expect((await library.books()).single.downloaded, 2);
    expect(tester.takeException(), isNull);
  });
}
