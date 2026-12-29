import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/bridge/wire.dart' as wire;
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/linked_library.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/sources/data/chapter_preview.dart';
import 'package:omnira/features/sources/data/wasm_backend_native.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/browse_page.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVault, TestVerifier;
import 'fixtures.dart';

class _Catalog extends TestCatalog implements OrderedCatalog {
  int? publicationStatus;
  int visits = 0;
  final queries = <(String, String)>[];

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    queries.add((source.id, query));
    return const [];
  }

  bool offline = false;
  _Catalog() {
    release.complete();
    chapters.add((
      title: 'Winter',
      uploadedAtMs: null,
      url: book.url.resolve('/winter'),
    ));
  }

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async => page == 1 ? [book] : [];

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    visits++;
    if (offline) {
      throw SourceFailure(
        SourceIssue.network,
        operation: SourceOperation.catalog,
        cause: StateError('private-offline'),
      );
    }
    return (
      book: book,
      genres: null,
      publicationStatus: publicationStatus,
      summary: 'Salt.',
      chapters: [
        (title: 'Summer', uploadedAtMs: null, url: book.url.resolve('/new')),
        (title: 'Changed title', uploadedAtMs: null, url: chapters[2].url),
        chapters[0],
        chapters[1],
      ],
    );
  }
}

final _picture = wire.WasmChapterPageContent(
  kind: 'image_url',
  url: 'private-image',
  alt: 'private-caption',
);
final _text = wire.WasmChapterPageContent(
  kind: 'text',
  text: ' partial prose ',
);

class _Pictures extends _Catalog {
  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    calls.add(chapter.title);
    return sourcePreviewText([if (chapter.title == 'Summer') _text, _picture]);
  }
}

class _DelayedCatalog extends _Catalog implements ScopedCatalog {
  final pending = Completer<String>();
  Future<void>? waitForDetails;
  CatalogSelection? opening;
  CatalogSelection? reading;

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) async {
    opening = selection;
    if (waitForDetails case final delay?) await delay;
    return super.details(source, book);
  }

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) {
    reading = selection;
    calls.add(chapter.title);
    return pending.future;
  }
}

class _PageQueue extends QueueProbe implements PendingDownloadIndex {
  Set<int> pending = {};

  @override
  Future<Set<int>> pendingChapters(int bookId) async => pending;
}

class _Local extends PreviewLibrary {
  _Local() : super(empty: true);
  int scans = 0, contentsCalls = 0, saves = 0;
  int checks = 0, revision = 0;
  bool failLookup = false;
  Future<void>? pendingLookup;
  final writes = <(int, int, Uri)>[];

  @override
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  ) {
    writes.add((id, index, url));
    return super.storeLinked(id, revision, index, url, text);
  }

  @override
  Future<CatalogLink?> linkedCatalog(
    String sourceId,
    Uri bookUrl, {
    Uri? chapterUrl,
  }) async {
    checks++;
    if (pendingLookup case final pending?) await pending;
    if (failLookup) {
      throw SourceFailure(
        SourceIssue.catalogLibrary,
        operation: SourceOperation.catalog,
        cause: StateError('private-test-input'),
      );
    }
    final row = await super.linkedCatalog(
      sourceId,
      bookUrl,
      chapterUrl: chapterUrl,
    );
    if (row == null) return null;
    return (
      book: row.book,
      read: row.read,
      revision: revision,
      ordinal: row.ordinal,
    );
  }

  @override
  Future<List<int>> linkedIds() async {
    scans++;
    return super.linkedIds();
  }

  @override
  Future<List<Book>> books() async {
    scans++;
    return super.books();
  }

  @override
  Future<List<ChapterInfo>> contents(int id) {
    contentsCalls++;
    return super.contents(id);
  }

  @override
  Future<Book> linkSource(String sourceId, BookDetails details) {
    saves++;
    return super.linkSource(sourceId, details);
  }
}

Future<Book> _seed(_Local library, _Catalog catalog, {String? sourceId}) async {
  final saved = await library.linkSource(
    sourceId ?? testSource.id,
    catalog.current,
  );
  await library.markRead(saved.id, 0, true);
  await library.storeLinked(
    saved.id,
    0,
    2,
    catalog.chapters[2].url,
    'Local winter.\n' * 84,
  );
  await library.position(saved.id, 2, .61);
  return saved;
}

Future<SourceLibrary> _show(
  WidgetTester tester,
  _Local library,
  _Catalog catalog, {
  String language = 'es',
  double scale = 1,
  SaveSelection? save,
  QueueProbe? queue,
  Source? installed,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final settings = ReadingPreferences(null);
  final registry = SourceRegistry(Store());
  final source = installed ?? testSource;
  await registry.install([source], null);
  final service = SourceLibrary(
    library,
    registry,
    catalog,
    queue ?? QueueProbe(),
  );
  addTearDown(settings.dispose);
  addTearDown(service.dispose);
  await tester.pumpWidget(
    DownloadScope(
      downloads: service,
      child: ReadingScope(
        preferences: settings,
        child: localizedFeature(
          DetailsPage(
            match: (source: source, book: catalog.book),
            onSave: save ?? service.save,
          ),
          language: language,
          scale: scale,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

void main() {
  test('retired reads reject before opening the native engine', () async {
    final backend = NativeWasmBackend();
    final catalog = _Catalog();
    final scope = (current: () => false, whilePresented: () => false);
    final cancelled = throwsA(
      isA<SourceFailure>().having(
        (failure) => failure.issue,
        'issue',
        SourceIssue.cancelled,
      ),
    );
    await expectLater(
      backend.details(testSource, catalog.book, selection: scope),
      cancelled,
    );
    await expectLater(
      backend.read(testSource, catalog.chapters.first, selection: scope),
      cancelled,
    );
  });

  test(
    'a delayed details request belongs to one visit and installation',
    () async {
      final gate = Completer<void>();
      final catalog = _DelayedCatalog()..waitForDetails = gate.future;
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final service = SourceLibrary(_Local(), registry, catalog, QueueProbe());
      addTearDown(service.dispose);
      final visit = await service.visitCatalog((
        source: testSource,
        book: catalog.book,
      ));
      final first = visit.loadDetails(
        selection: (current: () => true, whilePresented: () => true),
      );
      expect(visit.details, same(first));
      final owner = catalog.opening!;
      expect(owner.current(), isTrue);
      await registry.enable(testSource.id, false);
      await registry.enable(testSource.id, true);
      expect(owner.current(), isFalse);
      expect(owner.whilePresented(), isFalse);
      gate.complete();
      await expectLater(first, throwsA(isA<SourceFailure>()));
      expect(catalog.visits, 1);
    },
  );

  testWidgets('Back retires a delayed chapter preview before its failure', (
    tester,
  ) async {
    final catalog = _DelayedCatalog();
    final library = _Local();
    await _show(tester, library, catalog);
    // The two Summer rows share a title. Build the list around their
    // unique neighbour before selecting the first, unmapped chapter.
    await tester.scrollUntilVisible(
      find.text('Changed title'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final chapter = find.text('Summer').first;
    await tester.ensureVisible(chapter);
    await tester.pumpAndSettle();
    expect(chapter.hitTestable(), findsOneWidget);
    await tester.tap(chapter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final owner = catalog.reading!;
    expect(owner.current(), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(owner.current(), isFalse);
    expect(owner.whilePresented(), isFalse);
    catalog.pending.completeError(
      const SourceFailure(SourceIssue.illustratedChapter),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DetailsPage), findsOneWidget);
    expect(catalog.calls, ['Summer']);
    expect(library.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final leave in [false, true]) {
    testWidgets(
      leave
          ? 'Back cancels a linked chapter before a late response can save'
          : 'a verification overlay preserves one linked read and one write',
      (tester) async {
        final catalog = _DelayedCatalog();
        final library = _Local();
        final saved = await _seed(library, catalog);
        library.writes.clear();
        await _show(tester, library, catalog);
        final chapter = find.text('Spring');
        await tester.scrollUntilVisible(
          chapter,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        // Lay out the scrolled row above the fixed download button. After
        // the tap the read stays pending until the test completes it.
        await tester.pumpAndSettle();
        expect(chapter.hitTestable(), findsOneWidget);
        await tester.tap(chapter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        final owner = catalog.reading!;
        expect(find.byType(ReaderPage), findsOneWidget);
        expect(owner.current(), isTrue);
        if (leave) {
          await tester.binding.handlePopRoute();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(owner.current(), isFalse);
          expect(owner.whilePresented(), isFalse);
        } else {
          final navigator = tester.state<NavigatorState>(
            find.byType(Navigator),
          );
          final verification = navigator.push<void>(
            MaterialPageRoute(builder: (_) => const Scaffold()),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(owner.current(), isFalse);
          expect(owner.whilePresented(), isTrue);
          navigator.pop();
          await verification;
          expect(owner.current(), isTrue);
        }
        catalog.pending.complete('Spring text.');
        await tester.pumpAndSettle();
        expect(catalog.calls, ['Spring']);
        expect(library.writes, [
          if (!leave) (saved.id, 0, catalog.chapters.first.url),
        ]);
        expect((await library.contents(saved.id)).first.available, !leave);
        if (leave) {
          final book = (await library.books()).single;
          expect((book.chapter, book.progress), (2, .61));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (code, label, icon) in const [
    (null, 'Desconocido', Icons.info_rounded),
    (0, 'Desconocido', Icons.info_rounded),
    (1, 'En curso', Icons.schedule_rounded),
    (2, 'Completado', Icons.done_all_rounded),
    (3, 'Con licencia', Icons.info_rounded),
    (4, 'Publicación finalizada', Icons.done_all_rounded),
    (5, 'Cancelado', Icons.info_rounded),
    (6, 'En pausa', Icons.info_rounded),
    (99, 'Desconocido', Icons.info_rounded),
  ]) {
    testWidgets('catalog status $code is announced in Spanish', (tester) async {
      final catalog = _Catalog()..publicationStatus = code;
      await _show(tester, _Local(), catalog);
      final header = find.byType(BookHeader);
      final status = find.descendant(of: header, matching: find.text(label));
      expect(tester.getSemantics(status).label, contains(label));
      final badge = find
          .ancestor(of: status, matching: find.byType(Wrap))
          .first;
      expect(
        find.descendant(of: badge, matching: find.byIcon(icon)),
        findsOneWidget,
      );
      expect(catalog.visits, 1);
    });
  }

  testWidgets(
    'a title search waits for confirmation and respects enabled sources',
    (tester) async {
      final catalog = _Catalog();
      final library = _Local();
      final service = await _show(tester, library, catalog);
      Source other(String id, {bool adult = false, bool searchable = true}) =>
          Source(
            id: id,
            name: id,
            base: testSource.base,
            language: 'en',
            version: 1,
            adult: adult,
            canSearch: searchable,
          );
      final registry = service.registry;
      await registry.setShowAdult(true);
      await registry.install([
        other('disabled'),
        other('hidden', adult: true),
        other('list', searchable: false),
      ], null);
      await registry.enable('disabled', false);
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(BookHeader)).l10n;
      final title = find.text(catalog.book.title);
      expect(
        tester.getSemantics(title),
        isSemantics(
          isButton: true,
          isHeader: true,
          hasTapAction: true,
          hasLongPressAction: true,
        ),
      );
      final search = find.text(labels.sourceHubSearchAll);
      await tapVisible(tester, title);
      expect(find.text(labels.bookCopyTitle), findsOneWidget);
      expect(search, findsOneWidget);
      expect(catalog.queries, isEmpty);
      await tapVisible(tester, find.text(labels.close));
      expect(find.byType(BrowsePage), findsNothing);
      expect(catalog.queries, isEmpty);
      await tapVisible(tester, title);
      await tapVisible(tester, search);
      final field = find.byType(TextField);
      expect(
        tester.widget<TextField>(field).controller!.text,
        catalog.book.title,
      );
      expect(tester.widget<BrowsePage>(find.byType(BrowsePage)).sources, [
        testSource,
      ]);
      expect(find.text(testSource.name), findsOneWidget);
      expect(catalog.queries, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalog.queries, isEmpty);
      expect(catalog.visits, 1);
      await tapVisible(tester, title);
      await tapVisible(tester, search);
      await tester.enterText(field, 'Edited');
      expect(catalog.queries, isEmpty);
      await tester.pumpAndSettle();
      expect(search, findsOneWidget);
      expect(
        tester.getSemantics(search),
        isSemantics(isButton: true, hasTapAction: true),
      );
      await tapVisible(tester, search);
      expect(catalog.queries, [(testSource.id, 'Edited')]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalog.visits, 1);
      expect(find.byType(DetailsPage), findsOneWidget);
      await tapVisible(tester, title);
      await tapVisible(tester, search);
      await service.registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(catalog.queries, hasLength(1));
    },
  );

  testWidgets(
    'a local title stays private on cancel, session change and a disabled source',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final prefix = 'e\u0301' * 199 + '\u{1F469}\u{1F3FF}\u200D\u{1F680}';
      final book = await library.saveBook('${prefix}End', 'Author', [
        (title: 'Opening', text: 'Start'),
      ]);
      final catalog = _Catalog();
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final service = SourceLibrary(library, registry, catalog, QueueProbe());
      final settings = ReadingPreferences(null);
      final owner = SecurityController(
        AppLock(TestVault(), TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => true,
        supportsDevice: () async => false,
      );
      await owner.load();
      addTearDown(owner.dispose);
      addTearDown(settings.dispose);
      addTearDown(service.dispose);
      await tester.pumpWidget(
        SecurityScope(
          controller: owner,
          child: DownloadScope(
            downloads: service,
            child: localizedFeature(
              BookPage(book: book, library: library, settings: settings),
              language: 'ar',
              scale: 1.6,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final header = find.byType(BookHeader);
      final labels = tester.element(header).l10n;
      final title = find.descendant(
        of: header,
        matching: find.text(book.title),
      );
      final search = find.text(labels.sourceHubSearchAll);
      await tapVisible(tester, title);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byWidgetPredicate(
            (widget) => widget is SelectableText && widget.data == book.title,
          ),
        ),
        findsOneWidget,
      );
      expect(search, findsOneWidget);
      await tapVisible(tester, search);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).controller!.text, prefix);
      expect(catalog.queries, isEmpty);
      final submit = tester.widget<TextField>(field).onSubmitted!;
      owner.background();
      owner.resume();
      submit(prefix);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(catalog.queries, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await registry.enable(testSource.id, false);
      await tapVisible(tester, title);
      await tapVisible(tester, search);
      expect(find.text(labels.sourceHubNoSearch), findsOneWidget);
      expect(find.byType(BrowsePage), findsNothing);
      expect(catalog.queries, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  test('text previews preserve prose and never drop an image part', () {
    final html = wire.WasmChapterPageContent(kind: 'html', html: ' body ');
    expect(sourcePreviewText([_text, html]), 'partial prose\n\nbody');
    for (final pages in [
      [_picture],
      [_text, _picture],
      [_picture, html],
    ]) {
      expect(
        () => sourcePreviewText(pages),
        throwsA(
          isA<SourceFailure>()
              .having((e) => e.issue, 'reason', SourceIssue.illustratedChapter)
              .having((e) => e.operation, 'operation', SourceOperation.read),
        ),
      );
    }
    expect(
      () => sourcePreviewText([]),
      throwsA(
        isA<SourceFailure>().having(
          (e) => e.issue,
          'reason',
          SourceIssue.content,
        ),
      ),
    );
  });

  testWidgets(
    'a picture preview downloads only the explicitly chosen chapter',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final catalog = _Pictures();
      final queue = QueueProbe();
      await _show(tester, library, catalog, queue: queue, scale: 1.25);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tester.scrollUntilVisible(
        find.text('Changed title'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tapVisible(tester, find.text('Summer').first);
      expect(find.text(labels.safeSourceIllustratedChapter), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      expect(find.byType(ChapterBody), findsNothing);
      expect(find.text(labels.tryAgain), findsNothing);
      await tapVisible(tester, find.byTooltip(labels.nextChapter));
      expect(find.text(labels.safeSourceIllustratedChapter), findsOneWidget);
      expect(queue.adds, isEmpty);
      expect(library.saves, 0);
      await tapVisible(tester, find.text(labels.catalogDownload(1)));
      final saved = (await library.books()).single;
      expect(queue.adds.single.$1, saved.id);
      expect(queue.adds.single.$2, [1]);
      expect(catalog.calls, ['Summer', 'Changed title']);
      expect(find.text(labels.catalogSaved), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a declared manhwa opens without text preview or queue activity',
    (tester) async {
      final library = _Local();
      final catalog = _Pictures();
      final saved = await _seed(library, catalog);
      final queue = _PageQueue();
      final source = Source(
        id: testSource.id,
        name: testSource.name,
        language: testSource.language,
        base: testSource.base,
        version: testSource.version,
        supportedTypes: const ['manhwa'],
      );
      final service = await _show(
        tester,
        library,
        catalog,
        queue: queue,
        installed: source,
      );
      var opens = 0;
      Future<bool> open(
        ActiveBookLink link,
        Source owner,
        RemoteChapter row,
      ) async {
        expect(owner, same(source));
        expect(row.url, catalog.chapters[1].url);
        expect(link.mapped, contains(1));
        opens++;
        return true;
      }

      await service.readNow(saved.id, 1, () => true, openPages: open);
      expect(opens, 1);
      expect(catalog.calls, isEmpty);
      expect(queue.adds, isEmpty);
      expect(queue.starts, 0);
      expect((await library.headingAt(saved.id, 1))!.available, isFalse);

      // An explicit offline copy remains a different operation. A later
      // local open must work even when the source is no longer enabled.
      queue.onAdd = () async {
        expect((await library.headingAt(saved.id, 1))!.available, isFalse);
        await library.storeLinked(
          saved.id,
          0,
          1,
          catalog.chapters[1].url,
          'Complete worker copy',
        );
        return const DownloadSnapshot(revision: 1);
      };
      await service.download(saved, [1]);
      await service.registry.enable(source.id, false);
      await service.readNow(saved.id, 1, () => true, openPages: open);
      expect(opens, 1);
      expect(queue.adds.single.$2, [1]);
      expect(catalog.calls, isEmpty);
      expect((await library.headingAt(saved.id, 1))!.available, isTrue);
    },
  );

  testWidgets('an oversized image chapter can open page by page', (
    tester,
  ) async {
    final library = _Local();
    final catalog = _Pictures();
    final saved = await _seed(library, catalog);
    final queue = _PageQueue()
      ..response = DownloadSnapshot(
        revision: 2,
        jobs: [
          DownloadJob(
            bookId: saved.id,
            title: saved.title,
            total: 1,
            completed: 0,
            state: DownloadState.failed,
            failure: DownloadFailure.content,
          ),
        ],
      );
    final service = await _show(tester, library, catalog, queue: queue);
    var opened = false;
    await service.readNow(
      saved.id,
      1,
      () => true,
      openPages: (link, source, _) async {
        expect(link.sourceId, source.id);
        expect(link.mapped, contains(1));
        opened = true;
        return true;
      },
    );
    expect(opened, isTrue);
    expect((await library.headingAt(saved.id, 1))!.available, isFalse);
    expect(catalog.calls, ['Summer']);
    expect(queue.adds, isEmpty);
    expect(queue.actions, isEmpty);
    expect(queue.starts, 0);
  });

  testWidgets('a paused illustrated download stays paused on reader open', (
    tester,
  ) async {
    final library = _Local();
    final catalog = _Pictures();
    final saved = await _seed(library, catalog);
    final queue = _PageQueue()
      ..pending = {1}
      ..response = DownloadSnapshot(
        revision: 1,
        jobs: [
          DownloadJob(
            bookId: saved.id,
            title: saved.title,
            total: 1,
            completed: 0,
            state: DownloadState.paused,
          ),
        ],
      );
    final service = await _show(tester, library, catalog, queue: queue);
    await expectLater(
      service.readNow(saved.id, 1, () => true),
      throwsA(
        isA<SourceFailure>().having(
          (e) => e.issue,
          'reason',
          SourceIssue.illustratedChapter,
        ),
      ),
    );
    expect(queue.adds, isEmpty);
    expect(queue.actions, isEmpty);
    expect(queue.starts, 0);
  });

  testWidgets(
    'a changed link cannot approve an illustrated download or persist a partial read',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(380, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final catalog = _Pictures();
      final queue = QueueProbe();
      final saved = await _seed(library, catalog);
      final service = await _show(tester, library, catalog, queue: queue);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await expectLater(
        service.readNow(saved.id, 1, () => true),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.issue,
            'reason',
            SourceIssue.illustratedChapter,
          ),
        ),
      );
      expect((await library.contents(saved.id))[1].available, isFalse);
      await tapVisible(tester, find.text('Summer').first);
      library.revision++;
      await tapVisible(tester, find.text(labels.catalogDownload(1)));
      expect(find.text(labels.downloadChanged), findsOneWidget);
      expect(queue.adds, isEmpty);
      final book = (await library.books()).single;
      expect((book.count, book.progress, library.saves), (3, .61, 1));
    },
  );

  testWidgets(
    'backing out during download confirmation does not close the details page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(380, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final queue = QueueProbe();
      await _show(tester, library, _Pictures(), queue: queue);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tapVisible(tester, find.text('Summer').first);
      final gate = Completer<void>();
      library.pendingLookup = gate.future;
      final before = library.checks;
      await tester.tap(find.text(labels.catalogDownload(1)));
      await tester.pump();
      expect(library.checks, before + 1);
      await tester.binding.handlePopRoute();
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(DetailsPage), findsOneWidget);
      expect(queue.adds, isEmpty);
      expect(library.saves, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish source details distinguish saved progress from current source totals and open the same unstarred book',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      await _show(tester, library, catalog);
      final header = tester.widget<BookHeader>(find.byType(BookHeader));
      expect((header.chapters, header.read), (3, 1));
      expect(find.text('En la biblioteca'), findsOneWidget);
      expect(find.text('Abrir en la biblioteca'), findsOneWidget);
      expect(find.text('4 capítulos en la fuente'), findsOneWidget);
      expect(find.text('Buscar títulos relacionados'), findsOneWidget);
      expect(find.text('Seleccionar capítulos'), findsOneWidget);
      expect(find.text('Descargar todo'), findsOneWidget);
      expect(find.text('Añadir a la biblioteca'), findsNothing);
      expect((library.scans, library.contentsCalls, library.saves), (0, 0, 1));
      expect(catalog.calls, isEmpty);
      await tapVisible(tester, find.text('Abrir en la biblioteca'));
      final page = tester.widget<BookPage>(find.byType(BookPage));
      expect(
        (page.book.id, page.book.favorite, page.book.chapter),
        (saved.id, false, 2),
      );
      expect(page.book.progress, .61);
      await library.markRead(saved.id, 1, true);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<BookHeader>(find.byType(BookHeader)).read, 2);
      expect(catalog.visits, 1);
      expect(library.saves, 1);
      final book = (await library.books()).single;
      expect((book.count, book.favorite), (3, false));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'A reordered chapter resumes the stored ordinal by key while a same-title remote chapter remains a preview',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(380, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      await library.favorite(saved.id, true);
      await _show(tester, library, catalog);
      await tapVisible(tester, find.text('Changed title'));
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(
        (reader.book.id, reader.start, reader.book.favorite),
        (saved.id, 2, true),
      );
      expect(reader.book.progress, .61);
      expect(find.textContaining('Local winter.'), findsWidgets);
      expect(catalog.calls, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Summer').first);
      expect(find.byType(ReaderPage), findsNothing);
      expect(find.textContaining('Read Summer'), findsOneWidget);
      expect(catalog.calls, ['Summer']);
      final labels = tester.element(find.byType(ChapterBody)).l10n;
      await tapVisible(tester, find.byTooltip(labels.nextChapter));
      final resumed = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect((resumed.book.id, resumed.start), (saved.id, 2));
      expect(catalog.calls, ['Summer']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final current = (await library.books()).single;
      expect(
        (current.id, current.chapter, current.count, current.favorite),
        (saved.id, 2, 3, true),
      );
      expect(current.progress, closeTo(.61, .01));
      expect((library.saves, catalog.visits), (1, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'A different source cannot claim the same title or URL and an explicit save updates this route',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      await _seed(library, catalog, sourceId: 'different.source');
      await _show(tester, library, catalog);
      expect(find.text('Añadir a la biblioteca'), findsOneWidget);
      expect(tester.widget<BookHeader>(find.byType(BookHeader)).read, 0);
      await tapVisible(tester, find.text('Añadir a la biblioteca'));
      expect(find.text('Abrir en la biblioteca'), findsOneWidget);
      expect((await library.books()).length, 2);
      expect((library.saves, catalog.visits), (2, 1));
      expect(catalog.calls, isEmpty);
    },
  );

  testWidgets(
    'A removed link is refreshed before opening or downloading and cannot silently recreate a book',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      await _show(tester, library, catalog);
      await library.remove(saved.id);
      await tapVisible(tester, find.text('Descargar todo'));
      expect(find.text('Añadir a la biblioteca'), findsOneWidget);
      expect(await library.books(), isEmpty);
      expect((library.saves, catalog.visits), (1, 1));
      expect(catalog.calls, isEmpty);
      expect(find.byType(BookPage), findsNothing);
      expect(find.byType(ReaderPage), findsNothing);
    },
  );

  testWidgets(
    'A narrow RTL source detail opens no stale chapter after source deactivation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final catalog = _Catalog();
      await _seed(library, catalog);
      final service = await _show(
        tester,
        library,
        catalog,
        language: 'ar',
        scale: 1.35,
      );
      final context = tester.element(find.byType(DetailsPage));
      expect(Directionality.of(context), TextDirection.rtl);
      expect(find.text(context.l10n.inLibrary), findsOneWidget);
      final entry = find.text('Changed title');
      await tester.scrollUntilVisible(
        entry,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await service.registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      if (entry.evaluate().isNotEmpty) await tapVisible(tester, entry);
      expect(find.byType(ReaderPage), findsNothing);
      expect(catalog.calls, isEmpty);
      expect(library.saves, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Long press checks membership while offline before fetching remote details or saving',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final service = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(service.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: localizedFeature(
            BrowsePage(sources: [testSource], onSave: service.save),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        (catalog.visits, library.scans, library.contentsCalls, library.checks),
        (0, 0, 0, 0),
      );
      await tester.longPress(find.text('Waves').first);
      await tester.pumpAndSettle();
      expect(find.text('En la biblioteca'), findsOneWidget);
      expect((catalog.visits, library.saves), (0, 1));
      expect((await library.books()).single.progress, .61);
      await library.remove(saved.id);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Waves').first);
      await tester.pumpAndSettle();
      expect((catalog.visits, library.saves), (1, 2));
      expect((await library.books()).single.count, 4);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'A concurrent add cannot turn an ordinary add into an update or a download',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      late SourceLibrary service;
      service = await _show(
        tester,
        library,
        catalog,
        save: (source, details, batch, {existing}) async {
          expect(existing, isNull);
          await _seed(library, catalog);
          await service.save(source, details, batch, existing: existing);
        },
      );
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tapVisible(tester, find.text(labels.addToLibrary));
      expect(find.text(labels.addedToLibrary), findsNothing);
      expect(find.text(labels.downloadChanged), findsOneWidget);
      expect(find.text(labels.catalogOpenLibrary), findsOneWidget);
      final after = (await library.books()).single;
      expect((after.count, after.progress, library.saves), (3, .61, 1));
      expect(catalog.calls, isEmpty);
    },
  );

  testWidgets(
    'Only a confirmed saved-book download may append the new chapter',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      late SourceLibrary service;
      service = await _show(
        tester,
        library,
        catalog,
        save: (source, details, batch, {existing}) async {
          expect(existing, (bookId: saved.id, revision: 0));
          await service.save(source, details, batch, existing: existing);
        },
      );
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tapVisible(tester, find.text(labels.selectChapters));
      await tapVisible(tester, find.text('Summer').first);
      await tapVisible(tester, find.text('Descargar 1'));
      final after = (await library.books()).single;
      expect((after.id, after.count, after.progress), (saved.id, 4, .61));
      expect((await library.read(saved.id, 2)).text, contains('Local winter.'));
      expect(catalog.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'A local failure has a private Spanish retry and never enables Add',
    (tester) async {
      final library = _Local()..failLookup = true;
      final catalog = _Catalog();
      await _seed(library, catalog);
      await _show(tester, library, catalog);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(labels.shelfLoadFailed), findsOneWidget);
      expect(find.textContaining('private-test-input'), findsNothing);
      expect(find.text(labels.addToLibrary), findsNothing);
      library.failLookup = false;
      await tapVisible(tester, find.text(labels.tryAgain));
      expect(find.text(labels.catalogOpenLibrary), findsOneWidget);
      expect((library.checks, library.saves, catalog.visits), (2, 1, 1));
    },
  );

  testWidgets(
    'The same key after a migration and undo requires an additional deliberate tap',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      await _show(tester, library, catalog);
      library.revision = 2;
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tapVisible(tester, find.text(labels.catalogOpenLibrary));
      expect(find.text(labels.downloadChanged), findsOneWidget);
      expect(find.byType(BookPage), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text(labels.catalogOpenLibrary));
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, saved.id);
      expect((catalog.visits, library.saves), (1, 1));
    },
  );

  testWidgets(
    'A source error leaves a saved book available and requires an explicit network retry',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog()..offline = true;
      final saved = await _seed(library, catalog);
      await _show(tester, library, catalog);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(labels.downloadNetwork), findsOneWidget);
      expect(find.textContaining('private-offline'), findsNothing);
      expect(find.text(labels.addToLibrary), findsNothing);
      expect(find.text(labels.downloadAll), findsNothing);
      await tapVisible(tester, find.text(labels.catalogOpenLibrary));
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, saved.id);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect((catalog.visits, library.saves), (1, 1));
      expect(find.text(labels.downloadNetwork), findsOneWidget);
      catalog.offline = false;
      await tapVisible(tester, find.text(labels.tryAgain));
      expect(find.text(labels.catalogSourceChapters(4)), findsOneWidget);
      expect((catalog.visits, library.saves), (2, 1));
    },
  );

  testWidgets(
    'Only a visited tile gets a saved badge and a nested removal clears it without another query',
    (tester) async {
      final library = _Local();
      final catalog = _Catalog();
      final saved = await _seed(library, catalog);
      final settings = ReadingPreferences(null);
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final service = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(settings.dispose);
      addTearDown(service.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: ReadingScope(
            preferences: settings,
            child: localizedFeature(
              BrowsePage(sources: [testSource], onSave: service.save),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final badge = find.byIcon(Icons.library_add_check_rounded);
      expect(badge, findsNothing);
      expect(library.checks, 0);
      await tapVisible(tester, find.text('Waves').first);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(badge, findsOneWidget);
      expect(library.checks, 1);
      await tapVisible(tester, find.text('Waves').first);
      await tapVisible(tester, find.text('Abrir en la biblioteca'));
      expect(find.byType(BookPage), findsOneWidget);
      await library.remove(saved.id);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Añadir a la biblioteca'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BrowsePage), findsOneWidget);
      expect(badge, findsNothing);
      expect((library.checks, catalog.visits), (4, 2));
      expect(tester.takeException(), isNull);
    },
  );
}
