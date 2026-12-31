import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/downloads/domain/linked_library.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      final library = PreviewLibrary();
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
        url: testSource.base.resolve('/novel/streaming-save'),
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
            url: testSource.base.resolve('/novel/streaming-save/1'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      final s = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(s.addToLibrary), findsOneWidget);

      // Tap Add to library while page 2 is still streaming and let save finish
      // BEFORE page 2 arrives so we also verify automatic chapter sync on finish!
      await tester.tap(find.text(s.addToLibrary));
      await tester.pump();
      saveGate.complete();
      await tester.pump();
      await tester.pump();

      // Saved with 1 chapter so far; now page 2 finishes streaming.
      final beforeSync = await library.linkedCatalog(testSource.id, book.url);
      expect(beforeSync?.book.count, 1);

      catalog.page2Gate.complete((
        chapters: [
          (
            title: 'Chapter 2',
            url: testSource.base.resolve('/novel/streaming-save/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: false,
      ));
      await tester.pumpAndSettle();

      // Saved library book was automatically synced to all 2 streamed chapters!
      final afterSync = await library.linkedCatalog(testSource.id, book.url);
      expect(afterSync?.book.count, 2);

      // UI must NOT stay greyed out or stuck loading: no indeterminate loading
      // bar remains, "Open in library" is enabled, and both streamed chapters
      // remain visible!
      expect(
        find.byWidgetPredicate(
          (w) => w is LinearProgressIndicator && w.value == null,
        ),
        findsNothing,
      );
      expect(find.text(s.catalogOpenLibrary), findsOneWidget);
      final openBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text(s.catalogOpenLibrary),
          matching: find.byType(FilledButton),
        ),
      );
      expect(openBtn.onPressed, isNotNull);
      await tester.scrollUntilVisible(find.text('Chapter 1'), 200);
      expect(find.text('Chapter 1'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Chapter 2'), 200);
      expect(find.text('Chapter 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DetailsPage pipelines 2 chapter pages concurrently from page 3 onward in exact order',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final inFlight = <int>{};
      var maxConcurrent = 0;
      final gates = <int, Completer<ChapterBatch>>{};

      final catalog = _PipelinedFake(
        onPage: (page) {
          inFlight.add(page);
          if (inFlight.length > maxConcurrent) {
            maxConcurrent = inFlight.length;
          }
          final gate = Completer<ChapterBatch>();
          gates[page] = gate;
          return gate.future.whenComplete(() => inFlight.remove(page));
        },
      );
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
        title: 'Multi-Page Epic',
        author: 'Author',
        url: Uri.parse('https://example.org/novel/multi-page'),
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
      await tester.pump();
      await tester.pump();

      // Page 1 & 2 run sequentially.
      expect(gates.keys, [1]);
      gates[1]!.complete((
        chapters: [
          (
            title: 'Ch 1',
            url: Uri.parse('https://example.org/novel/multi-page/1'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      expect(gates.keys, [1, 2]);
      gates[2]!.complete((
        chapters: [
          (
            title: 'Ch 2',
            url: Uri.parse('https://example.org/novel/multi-page/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      // Pages 3 & 4 launch together in a polite 2x batch (never hammering with 4+).
      expect(gates.keys, [1, 2, 3, 4]);
      expect(maxConcurrent, 2);

      // Complete out of order (4 before 3) to verify strict chapter ordering.
      for (final p in [4, 3]) {
        gates[p]!.complete((
          chapters: [
            (
              title: 'Ch $p',
              url: Uri.parse('https://example.org/novel/multi-page/$p'),
              uploadedAtMs: null,
            ),
          ],
          hasNext: true,
        ));
      }
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      // Next 2x batch: pages 5 & 6.
      expect(gates.keys, [1, 2, 3, 4, 5, 6]);
      expect(maxConcurrent, 2);
      for (final p in [6, 5]) {
        gates[p]!.complete((
          chapters: [
            (
              title: 'Ch $p',
              url: Uri.parse('https://example.org/novel/multi-page/$p'),
              uploadedAtMs: null,
            ),
          ],
          hasNext: p < 6,
        ));
      }
      await tester.pumpAndSettle();

      expect(find.text('Ch 1'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Ch 6'), 200);
      expect(find.text('Ch 6'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DetailsPage respects Slow Mode (__omnira_request_delay_ms > 0) and fetches pages strictly sequentially',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final inFlight = <int>{};
      var maxConcurrent = 0;
      final gates = <int, Completer<ChapterBatch>>{};

      final catalog = _PipelinedFake(
        onPage: (page) {
          inFlight.add(page);
          if (inFlight.length > maxConcurrent) {
            maxConcurrent = inFlight.length;
          }
          final gate = Completer<ChapterBatch>();
          gates[page] = gate;
          return gate.future.whenComplete(() => inFlight.remove(page));
        },
      );
      final slowStore = _SlowModeStore(delayMs: 1500);
      final registry = SourceRegistry(slowStore);
      await registry.install([testSource], null);
      final downloads = SourceLibrary(
        _EmptyLibrary(),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final book = (
        title: 'Slow Mode Novel',
        author: 'Author',
        url: Uri.parse('https://example.org/novel/slow-mode'),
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
      await tester.pump();
      await tester.pump();

      for (var p = 1; p <= 4; p++) {
        expect(
          gates.keys,
          [for (var i = 1; i <= p; i++) i],
          reason: 'Slow mode must never launch page ${p + 1} before page $p completes',
        );
        expect(maxConcurrent, 1);
        gates[p]!.complete((
          chapters: [
            (
              title: 'Slow Ch $p',
              url: Uri.parse('https://example.org/novel/slow-mode/$p'),
              uploadedAtMs: null,
            ),
          ],
          hasNext: p < 4,
        ));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(maxConcurrent, 1);
      expect(find.text('Slow Ch 1'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Slow Ch 4'), 200);
      expect(find.text('Slow Ch 4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Leaving DetailsPage mid-stream hands off remaining pages to SourceLibrary and updates open BookPage live',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final prefs = ReadingPreferences(await SharedPreferences.getInstance());
      final gates = <int, Completer<ChapterBatch>>{};
      final catalog = _PipelinedFake(
        onPage: (page) => gates.putIfAbsent(page, Completer<ChapterBatch>.new).future,
      );
      final library = PreviewLibrary();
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
        title: 'Handoff Novel',
        author: 'Author',
        url: testSource.base.resolve('/novel/handoff'),
      );

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            DetailsPage(
              match: (source: testSource, book: book),
              onSave: (source, details, selection, {existing}) async {
                await library.addSource(source.id, details);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      // Page 1 arrives, user saves book to library while Page 2 is still in flight.
      gates[1]!.complete((
        chapters: [
          (
            title: 'Handoff Ch 1',
            url: testSource.base.resolve('/novel/handoff/1'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      final s = tester.element(find.byType(DetailsPage)).l10n;
      await tester.tap(find.text(s.addToLibrary));
      await tester.pump();
      await tester.pump();

      final linked = await library.linkedCatalog(testSource.id, book.url);
      expect(linked, isNotNull);
      expect(linked!.book.count, 1);

      // Navigate away from DetailsPage directly into BookPage while page 2 is still pending.
      // DetailsPage.dispose() hands off the remaining stream to SourceLibrary!
      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            BookPage(
              book: linked.book,
              library: library,
              settings: prefs,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // BookPage should show the live streaming indicator and count label
      // while SourceLibrary continues streaming.
      expect(
        find.byWidgetPredicate(
          (w) => w is LinearProgressIndicator && w.value == null,
        ),
        findsOneWidget,
      );
      expect(find.text(s.bookLoadingChapters(1)), findsOneWidget);

      // Complete page 2 & page 3 on the handed-off stream.
      gates[2]!.complete((
        chapters: [
          (
            title: 'Handoff Ch 2',
            url: testSource.base.resolve('/novel/handoff/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      expect(gates.containsKey(3), isTrue);
      expect(gates.containsKey(4), isTrue);
      gates[3]!.complete((
        chapters: [
          (
            title: 'Handoff Ch 3',
            url: testSource.base.resolve('/novel/handoff/3'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: false,
      ));
      gates[4]!.complete((
        chapters: const <RemoteChapter>[],
        hasNext: false,
      ));
      await tester.pumpAndSettle();

      // Library DB and live BookPage both have all 3 chapters and streaming bar disappeared!
      final synced = await library.linkedCatalog(testSource.id, book.url);
      expect(synced?.book.count, 3);
      expect(
        find.byWidgetPredicate(
          (w) => w is LinearProgressIndicator && w.value == null,
        ),
        findsNothing,
      );
      expect(find.text(s.bookLoadingChapters(1)), findsNothing);
      await tester.scrollUntilVisible(find.text('Handoff Ch 3'), 200);
      expect(find.text('Handoff Ch 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'Bulk category refreshAll uses progressive streaming, respects Slow Mode, and emits live chapterStreamUpdates',
    () async {
      final inFlight = <int>{};
      var maxConcurrent = 0;
      var pageCalls = 0;
      final catalog = _PipelinedFake(
        onPage: (page) async {
          pageCalls++;
          inFlight.add(page);
          if (inFlight.length > maxConcurrent) {
            maxConcurrent = inFlight.length;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
          inFlight.remove(page);
          return (
            chapters: [
              (
                title: 'Bulk Ch $page',
                url: testSource.base.resolve('/novel/bulk/$page'),
                uploadedAtMs: null,
              ),
            ],
            hasNext: page < 4,
          );
        },
      );
      final library = _BulkPreviewLibrary();
      final saved = (await library.addSource(testSource.id, (
        book: (
          title: 'Bulk Novel',
          author: 'Author',
          url: testSource.base.resolve('/novel/bulk'),
        ),
        summary: 'Summary',
        genres: null,
        publicationStatus: 1,
        chapters: [
          (
            title: 'Bulk Ch 1',
            url: testSource.base.resolve('/novel/bulk/1'),
            uploadedAtMs: null,
          ),
        ],
      )))!;

      final registry = SourceRegistry(_SlowModeStore(delayMs: 1500));
      await registry.install([testSource], null);
      final downloads = SourceLibrary(
        library,
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final events = <BookChapterStreamState>[];
      final sub = downloads.chapterStreamUpdates.listen(events.add);
      addTearDown(sub.cancel);

      final report = await downloads.refreshAll(bookIds: [saved.id]);
      expect(report.checked, 1);
      expect(report.added, 3);
      expect(report.failed, 0);
      expect(maxConcurrent, 1);
      expect(pageCalls, 4);
      expect(events.any((e) => e.bookId == saved.id && e.streaming), isTrue);
      expect(events.last.streaming, isFalse);
      expect(events.last.chapterCount, 4);

      final linked = await library.linkedCatalog(
        testSource.id,
        testSource.base.resolve('/novel/bulk'),
      );
      expect(linked?.book.count, 4);
    },
  );

  testWidgets(
    'DownloadScope.openLinkedBook opens BookPage callback only when book is in library',
    (tester) async {
      final library = PreviewLibrary();
      final savedUrl = testSource.base.resolve('/novel/saved-direct');
      final unsavedUrl = testSource.base.resolve('/novel/unsaved-direct');
      final saved = (await library.addSource(testSource.id, (
        book: (title: 'Saved Direct', author: 'Author', url: savedUrl),
        summary: 'Summary',
        genres: null,
        publicationStatus: 1,
        chapters: [
          (
            title: 'Ch 1',
            url: testSource.base.resolve('/novel/saved-direct/1'),
            uploadedAtMs: null,
          ),
        ],
      )))!;
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final downloads = SourceLibrary(
        library,
        registry,
        _ProgressiveFake(),
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final openedIds = <int>[];
      late BuildContext captured;
      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          onOpenBook: (_, book) async => openedIds.add(book.id),
          child: localizedFeature(
            Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        await DownloadScope.openLinkedBook(captured, testSource.id, unsavedUrl),
        isFalse,
      );
      expect(openedIds, isEmpty);

      expect(
        await DownloadScope.openLinkedBook(captured, testSource.id, savedUrl),
        isTrue,
      );
      expect(openedIds, [saved.id]);
    },
  );

  testWidgets(
    'Add to library in live DownloadScope seamlessly replaces DetailsPage with BookPage and streams remaining chapters',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final prefs = ReadingPreferences(await SharedPreferences.getInstance());
      addTearDown(prefs.dispose);

      final gates = <int, Completer<ChapterBatch>>{};
      final catalog = _PipelinedFake(
        onPage: (page) =>
            gates.putIfAbsent(page, Completer<ChapterBatch>.new).future,
      );
      final library = PreviewLibrary();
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
        title: 'Unified Single Screen Novel',
        author: 'Author',
        url: testSource.base.resolve('/novel/unified-screen'),
      );

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          onOpenBook: (_, _) async {},
          child: ReadingScope(
            preferences: prefs,
            child: localizedFeature(
              DetailsPage(
                match: (source: testSource, book: book),
                onSave: (source, details, selection, {existing}) async {
                  await library.addSource(source.id, details);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      gates[1]!.complete((
        chapters: [
          (
            title: 'Unified Ch 1',
            url: testSource.base.resolve('/novel/unified-screen/1'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: true,
      ));
      await tester.pump();
      await tester.pump();

      final s = tester.element(find.byType(DetailsPage)).l10n;
      // Wide screen renders BookPage-identical Start reading CTA + book title!
      expect(find.text(s.bookStart), findsOneWidget);
      expect(find.text(s.addToLibrary), findsOneWidget);

      // Tap Add to library -> seamlessly replaces DetailsPage with BookPage!
      await tester.tap(find.text(s.addToLibrary));
      await tester.pump();
      await tester.pump();

      expect(find.byType(DetailsPage), findsNothing);
      expect(find.byType(BookPage), findsOneWidget);
      expect(find.text(s.bookLoadingChapters(1)), findsOneWidget);

      // Complete page 2 (final page) on the handed-off stream.
      gates[2]!.complete((
        chapters: [
          (
            title: 'Unified Ch 2',
            url: testSource.base.resolve('/novel/unified-screen/2'),
            uploadedAtMs: null,
          ),
        ],
        hasNext: false,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Unified Ch 2'), findsOneWidget);
      expect(find.text(s.bookLoadingChapters(1)), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DetailsPage shows Start reading FAB on narrow portrait and preserves chapter scroll across Add to library swap',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final prefs = ReadingPreferences(await SharedPreferences.getInstance());
      addTearDown(prefs.dispose);

      final chapters = [
        for (var i = 1; i <= 40; i++)
          (
            title: 'Scroll Ch $i',
            url: testSource.base.resolve('/novel/scroll-keep/$i'),
            uploadedAtMs: null,
          ),
      ];
      final catalog = _PipelinedFake(
        onPage: (page) async => (chapters: chapters, hasNext: false),
      );
      final library = PreviewLibrary();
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
        title: 'Scroll Keep Novel',
        author: 'Author',
        url: testSource.base.resolve('/novel/scroll-keep'),
      );

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          onOpenBook: (_, _) async {},
          child: ReadingScope(
            preferences: prefs,
            child: localizedFeature(
              DetailsPage(
                match: (source: testSource, book: book),
                onSave: (source, details, selection, {existing}) async {
                  await library.addSource(source.id, details);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(DetailsPage)).l10n;
      // Mobile portrait shows floating Start reading button without shifting chapters.
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.text(s.bookStart), findsOneWidget);

      // Resize to wide 2-column layout so we can scroll the right-hand chapter
      // list to chapter 25 while tapping Add to library on the left card!
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).last, const Offset(0, -1000));
      await tester.pumpAndSettle();

      await tester.tap(find.text(s.addToLibrary));
      await tester.pumpAndSettle();

      expect(find.byType(DetailsPage), findsNothing);
      final bookPage = tester.widget<BookPage>(find.byType(BookPage));
      expect(bookPage.initialChapter, isNotNull);
      expect(bookPage.initialChapter, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );
}

class _BulkPreviewLibrary extends PreviewLibrary implements BulkRefreshLibrary {
  @override
  Future<List<RefreshTarget>> bulkRefreshTargets(List<int> bookIds) =>
      refreshTargets(bookIds);
}

class _SlowModeStore extends Store implements WasmSourceBackend {
  _SlowModeStore({required this.delayMs});
  final int delayMs;

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async => [
    (key: '__omnira_request_delay_ms', value: '$delayMs'),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PipelinedFake implements ProgressiveCatalog {
  _PipelinedFake({required this.onPage});
  final Future<ChapterBatch> Function(int page) onPage;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async =>
      const [];

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) => throw UnimplementedError();

  @override
  Future<BookInfoResult> bookInfo(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) async => (
    details: (
      book: book,
      summary: 'Epic synopsis',
      genres: null,
      publicationStatus: null,
      chapters: const <RemoteChapter>[],
    ),
    chaptersKey: book.url.toString(),
  );

  @override
  Future<ChapterBatch> chapterPage(
    Source source,
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  }) => onPage(page);

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) async => 'body';
}
