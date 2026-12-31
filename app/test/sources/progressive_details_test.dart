import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/linked_library.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store;
import '../l10n/feature_locale.dart';
import 'fixtures.dart';

class _EmptyLibrary implements LinkedLibrary {
  @override
  Future<CatalogLink?> linkedCatalog(
    String sourceId,
    Uri bookUrl, {
    Uri? chapterUrl,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProgressiveFake implements ProgressiveCatalog {
  final infoGate = Completer<BookInfoResult>();
  final page1Gate = Completer<ChapterBatch>();
  final page2Gate = Completer<ChapterBatch>();
  final page2RetryGate = Completer<ChapterBatch>();
  int infoCalls = 0;
  final pageCalls = <int>[];
  int _page2Attempts = 0;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async =>
      const [];

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) => throw StateError('progressive catalog should not call monolithic details');

  @override
  Future<BookInfoResult> bookInfo(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) {
    infoCalls++;
    return infoGate.future;
  }

  @override
  Future<ChapterBatch> chapterPage(
    Source source,
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  }) {
    pageCalls.add(page);
    if (page == 1) return page1Gate.future;
    if (page == 2) {
      _page2Attempts++;
      return _page2Attempts == 1 ? page2Gate.future : page2RetryGate.future;
    }
    return Future.value((chapters: const <RemoteChapter>[], hasNext: false));
  }

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) async => 'Chapter body';
}

void main() {
  testWidgets(
    'DetailsPage opens immediately with browse data, streams chapter pages across focus loss, and resumes on partial failure',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final catalog = _ProgressiveFake();
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final downloads = SourceLibrary(
        _EmptyLibrary(),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final book = (
        title: 'Big Novel',
        author: 'Jane Author',
        url: Uri.parse('https://example.org/novel/big-novel'),
      );

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            DetailsPage(
              match: (source: testSource, book: book),
              onSave: (_, _, _, {existing}) async {},
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. Instant shell displays browse title & author immediately at 0ms.
      expect(find.text('Big Novel'), findsOneWidget);
      expect(find.text('Jane Author'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Simulate losing window focus while bookInfo is still in flight.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      // 2. Book details arrive -> synopsis shows immediately while chapters stream.
      catalog.infoGate.complete((
        details: (
          book: book,
          summary: 'A very long web novel synopsis.',
          genres: const ['Fantasy'],
          publicationStatus: 1,
          chapters: const <RemoteChapter>[],
        ),
        chaptersKey: book.url.toString(),
      ));
      await tester.pump();
      await tester.pump();

      expect(find.text('A very long web novel synopsis.'), findsOneWidget);
      expect(find.text('Fantasy'), findsOneWidget);
      expect(catalog.pageCalls, [1]);

      // 3. Page 1 of chapters arrives -> appears immediately while page 2 loads.
      catalog.page1Gate.complete((
        chapters: [
          (
            title: 'Chapter 1',
            url: Uri.parse('https://example.org/novel/big-novel/1'),
            uploadedAtMs: null,
          ),
          (
            title: 'Chapter 2',
            url: Uri.parse('https://example.org/novel/big-novel/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);
      expect(catalog.pageCalls, [1, 2]);

      // 4. Page 2 fails -> page 1 chapters and synopsis remain intact, retry resumes page 2.
      catalog.page2Gate.completeError(const SourceFailure(SourceIssue.network));
      await tester.pump();
      await tester.pump();

      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);
      final s = tester.element(find.byType(DetailsPage)).l10n;
      await tester.scrollUntilVisible(
        find.text(s.tryAgain),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text(s.tryAgain));
      await tester.pumpAndSettle();
      expect(find.text(s.tryAgain), findsOneWidget);

      await tester.tap(find.text(s.tryAgain));
      await tester.pump();

      catalog.page2RetryGate.complete((
        chapters: [
          (
            title: 'Chapter 3',
            url: Uri.parse('https://example.org/novel/big-novel/3'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: false,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Chapter 3'), findsOneWidget);
      expect(catalog.infoCalls, 1);
      expect(catalog.pageCalls, [1, 2, 2]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Add to library while chapters are streaming finishes cleanly without freezing UI',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final catalog = _ProgressiveFake();
      final library = _EmptyLibrary();
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final downloads = SourceLibrary(
        library,
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final book = (
        title: 'Streaming Save Novel',
        author: 'Jane Author',
        url: Uri.parse('https://example.org/novel/streaming-save'),
      );
      final saveGate = Completer<void>();

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            DetailsPage(
              match: (source: testSource, book: book),
              onSave: (source, details, selection, {existing}) async {
                await saveGate.future;
                await library.addSource(source.id, details);
              },
            ),
          ),
        ),
      );
      await tester.pump();

      catalog.infoGate.complete((
        details: (
          book: book,
          summary: 'Synopsis',
          genres: const ['Fantasy'],
          publicationStatus: 1,
          chapters: const <RemoteChapter>[],
        ),
        chaptersKey: book.url.toString(),
      ));
      await tester.pump();
      await tester.pump();

      // Page 1 arrives so "Add to library" is active while Page 2 is still in flight.
      catalog.page1Gate.complete((
        chapters: [
          (
            title: 'Chapter 1',
            url: Uri.parse('https://example.org/novel/streaming-save/1'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      final s = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(s.addToLibrary), findsOneWidget);

      // Tap Add to library while page 2 is still streaming.
      await tester.tap(find.text(s.addToLibrary));
      await tester.pump();

      // Page 2 completes RIGHT IN THE MIDDLE of onSave!
      catalog.page2Gate.complete((
        chapters: [
          (
            title: 'Chapter 2',
            url: Uri.parse('https://example.org/novel/streaming-save/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: false,
      ));
      await tester.pump();
      await tester.pump();

      // Now onSave finishes.
      saveGate.complete();
      await tester.pumpAndSettle();

      // UI must NOT stay greyed out or stuck loading: "Open in library" is enabled
      // and both streamed chapters remain visible!
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text(s.catalogOpenLibrary), findsOneWidget);
      final openBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text(s.catalogOpenLibrary),
          matching: find.byType(FilledButton),
        ),
      );
      expect(openBtn.onPressed, isNotNull);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
