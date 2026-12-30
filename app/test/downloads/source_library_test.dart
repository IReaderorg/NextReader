import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show ListTile, MaterialApp, Scaffold;
import 'package:omnira/app_services.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/linked_library.dart';
import 'package:omnira/features/downloads/domain/source_covers.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/shelf.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../sources/fixtures.dart';
import '../support/category_rules_fixture.dart';
import 'queue_probe.dart';

class Store implements SourceRepository {
  @override
  Future<List<InstalledSource>> load() async => [];
  @override
  Future<void> save(List<InstalledSource> entries) async {}
}

class TestCatalog implements Catalog {
  final book = (
    title: 'Waves',
    author: 'Artist',
    url: Uri.parse('https://novels.example.org/tide'),
  );
  final chapters = [
    for (final name in ['Spring', 'Summer'])
      (
        title: name,
        uploadedAtMs: null,
        url: Uri.parse('https://novels.example.org/tide/$name'),
      ),
  ];
  BookDetails get current => (
    book: book,
    genres: null,
    publicationStatus: null,
    summary: 'Salt.',
    chapters: chapters.toList(),
  );
  final started = Completer<void>();
  final release = Completer<void>();
  final calls = <String>[];
  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => [book];
  @override
  Future<BookDetails> details(Source source, RemoteBook book) async => current;
  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    calls.add(chapter.title);
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return 'Read ${chapter.title}';
  }
}

class _RefreshCatalog extends TestCatalog {
  final requests = <Uri>[];
  Future<void> Function()? onDetails;
  Uri? changedUrl;

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    requests.add(book.url);
    await onDetails?.call();
    return (
      book: (
        title: book.title,
        author: book.author,
        url: changedUrl ?? book.url,
      ),
      genres: null,
      publicationStatus: current.publicationStatus,
      summary: current.summary,
      chapters: current.chapters,
    );
  }
}

class _RefreshLibrary extends PreviewLibrary {
  _RefreshLibrary() : super(empty: true);

  final batches = <List<int>>[];
  int scans = 0, fullLinks = 0, contentsReads = 0, saves = 0;
  void Function()? onTargets;
  bool staleLink = false;
  bool replacedAfterSave = false;
  int? added;

  @override
  Future<List<int>> linkedIds() {
    scans++;
    return super.linkedIds();
  }

  @override
  Future<List<RefreshTarget>> refreshTargets(List<int> bookIds) async {
    batches.add(bookIds);
    final targets = await super.refreshTargets(bookIds);
    onTargets?.call();
    if (replacedAfterSave && saves > 0) {
      return [
        for (final target in targets)
          (
            bookId: target.bookId,
            revision: target.revision + 1,
            sourceId: target.sourceId,
            book: target.book,
          ),
      ];
    }
    return targets;
  }

  @override
  Future<LinkedBook?> linkedBook(int id) async {
    fullLinks++;
    final link = await super.linkedBook(id);
    if (!staleLink || link == null) return link;
    return LinkedBook(
      sourceId: link.sourceId,
      details: link.details,
      revision: 99,
    );
  }

  @override
  Future<List<ChapterInfo>> contents(int id) {
    contentsReads++;
    return super.contents(id);
  }

  @override
  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  ) async {
    saves++;
    final saved = await super.refreshLinked(id, revision, sourceId, details);
    return (book: saved.book, added: added ?? saved.added);
  }
}

class _CategoryRefreshLibrary extends _RefreshLibrary
    implements BulkRefreshLibrary {
  final applied = <int>[];

  @override
  Future<List<RefreshTarget>> bulkRefreshTargets(List<int> bookIds) =>
      refreshTargets(bookIds);

  @override
  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  ) async {
    final result = await super.refreshLinked(id, revision, sourceId, details);
    applied.add(result.book.id);
    return result;
  }
}

void main() {
  test(
    'image reader reports only the requested chapter after admission',
    () async {
      final library = PreviewLibrary(empty: true);
      final catalog = TestCatalog();
      final source = Source(
        id: testSource.id,
        name: testSource.name,
        base: testSource.base,
        language: testSource.language,
        version: 1,
        supportsContent: false,
      );
      final registry = SourceRegistry(Store());
      await registry.install([source], null);
      final store = PendingQueueProbe();
      final service = SourceLibrary(library, registry, catalog, store);
      addTearDown(service.dispose);
      final book = await library.linkSource(source.id, catalog.current);
      final chapter = catalog.chapters.first.url;
      Future<ReaderDownload> request() => service.downloadImageChapter(
        source: source,
        bookUrl: catalog.book.url,
        chapterUrl: chapter,
        bookId: book.id,
        revision: 0,
        ordinal: 0,
        current: () => true,
      );
      final other = DownloadJob(
        bookId: book.id,
        title: book.title,
        total: 1,
        completed: 0,
        state: DownloadState.queued,
      );
      store.response = DownloadSnapshot(revision: 1, jobs: [other]);
      store.lookup = () async => {1};
      Future<void> expectIssue(DownloadIssue issue) => expectLater(
        request(),
        throwsA(
          isA<DownloadException>().having((e) => e.issue, 'issue', issue),
        ),
      );
      await expectIssue(DownloadIssue.stale);
      store.onAdd = () async {
        store.lookup = () async => {0};
        return DownloadSnapshot(revision: 2, jobs: [other]);
      };
      expect(await request(), ReaderDownload.queued);
      store.response = DownloadSnapshot(revision: 2, jobs: [other]);
      expect(await request(), ReaderDownload.pending);
      for (final state in [DownloadState.paused, DownloadState.failed]) {
        store.response = DownloadSnapshot(
          revision: store.response.revision + 1,
          jobs: [
            DownloadJob(
              bookId: book.id,
              title: book.title,
              total: 1,
              completed: 0,
              state: state,
              failure: state == DownloadState.failed
                  ? DownloadFailure.storage
                  : null,
            ),
          ],
        );
        await expectIssue(
          state == DownloadState.paused
              ? DownloadIssue.paused
              : DownloadIssue.storage,
        );
      }
      expect(store.adds, hasLength(2));
      expect(store.actions, isEmpty);
      store.lookup = () async => {};
      store.onAdd = () async {
        await library.storeLinked(book.id, 0, 0, chapter, 'Offline');
        return const DownloadSnapshot(revision: 5);
      };
      expect(await request(), ReaderDownload.downloaded);
      expect(store.adds, hasLength(3));
      expect(store.starts, 0);
    },
  );

  testWidgets('Update category applies each of 129 linked books once', (
    tester,
  ) async {
    final library = _CategoryRefreshLibrary();
    final catalog = _RefreshCatalog();
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
    final settings = ReadingPreferences(null);
    final services = AppServices.create(
      categoryRules: CategoryRulesFixture(library),
    );
    addTearDown(services.dispose);
    addTearDown(settings.dispose);
    addTearDown(downloads.dispose);

    // A full-library refresh would also request this unselected book.
    await library.linkSource(testSource.id, catalog.current);
    final category = await library.createCollection('Selected shelf');
    final ids = <int>[];
    final urls = <Uri>[];
    for (var i = 0; i < 129; i++) {
      final url = testSource.base.resolve('/title/$i');
      final saved = await library.linkSource(testSource.id, (
        book: (title: 'Title $i', author: 'Writer', url: url),
        genres: null,
        publicationStatus: null,
        summary: '',
        chapters: [catalog.chapters.first],
      ));
      await library.assign(category, saved.id, true);
      ids.add(saved.id);
      urls.add(url);
    }
    await tester.pumpWidget(
      AppServicesScope(
        services: services,
        child: DownloadScope(
          downloads: downloads,
          child: MaterialApp(
            home: Scaffold(
              body: LibraryShelf(
                library: library,
                settings: settings,
                open: (_, _) async {},
                onImport: () {},
                onSources: () {},
                onRefresh: () async => fail('Unexpected full refresh.'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(LibraryShelf)).l10n;
    await tester.tap(find.byTooltip(s.moreOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.updateCategory));
    await tester.pumpAndSettle();
    expect(catalog.requests, isEmpty);
    await tester.tap(find.widgetWithText(ListTile, 'Selected shelf'));
    await tester.pumpAndSettle();

    // Each target is rechecked after its catalog response, including #129.
    expect(library.batches, [
      ids.take(128).toList(),
      for (final id in ids.take(128)) [id],
      [ids.last],
      [ids.last],
    ]);
    expect(catalog.requests, urls);
    expect(library.applied, ids);
    final last = await library.linkedBook(ids.last);
    expect(last!.details.chapters, catalog.chapters);
  });

  test(
    'eviction binds the displayed catalog and exact approved copies',
    () async {
      final store = ReviewedQueueProbe()
        ..response = const DownloadSnapshot(revision: 3, jobs: [paused]);
      final service = SourceLibrary(
        PreviewLibrary(empty: true),
        SourceRegistry(Store()),
        TestCatalog(),
        store,
      );
      addTearDown(service.dispose);
      final selected = {2, 1};
      final apply = await service.reviewEviction(
        2,
        selected,
        readRevision: 'read',
      );
      selected.clear();
      expect(store.previews.single.$1, 2);
      expect(store.previews.single.$2, [2, 1]);
      expect(store.previews.single.$3, 'read');
      expect(store.evictions, isEmpty);
      await apply();
      expect(store.evictions.single.$1, 2);
      expect(store.evictions.single.$2, [2, 1]);
      expect(store.evictions.single.$3, 'approved');
      expect(service.queue.revision, 3);
      expect(store.starts, 0);

      final stale = throwsA(
        isA<DownloadException>().having(
          (e) => e.issue,
          'issue',
          DownloadIssue.stale,
        ),
      );
      await expectLater(apply(), stale);
      final outdated = await service.reviewEviction(2, {
        0,
      }, readRevision: 'next');
      store.stale = true;
      await expectLater(outdated(), stale);
      final retired = await service.reviewEviction(2, {
        1,
      }, readRevision: 'next');
      service.forgetLibrary();
      await expectLater(retired(), stale);
      await expectLater(
        service.reviewEviction(2, {0}, readRevision: null),
        throwsA(isA<DownloadException>()),
      );
      expect(store.evictions, hasLength(2));
      expect(store.excludes, isEmpty);
      expect(service.queue.jobs.single, same(paused));
    },
  );

  group('compact linked refresh', () {
    late _RefreshLibrary library;
    late _RefreshCatalog catalog;
    late SourceRegistry registry;
    late SourceLibrary service;
    late QueueProbe queue;

    setUp(() async {
      library = _RefreshLibrary();
      catalog = _RefreshCatalog();
      registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      queue = QueueProbe();
      service = SourceLibrary(library, registry, catalog, queue);
      addTearDown(service.dispose);
    });

    test('category and full refresh use ordered bounded targets without hydrating chapter lists', () async {
      final ids = <int>[];
      final urls = <Uri>[];
      for (var index = 0; index < 129; index++) {
        final url = testSource.base.resolve('/title/$index');
        final saved = await library.linkSource(testSource.id, (
          book: (title: 'Title $index', author: 'Writer', url: url),
          genres: null,
          publicationStatus: null,
          summary: '',
          chapters: catalog.chapters,
        ));
        ids.add(saved.id);
        urls.add(url);
      }
      final local = await library.importBook();
      final selection = [local.id, ...ids.reversed, 99999];
      final progress = <(int, int)>[];
      final selected = await service.refreshAll(
        bookIds: selection,
        progress: (current, total) => progress.add((current, total)),
      );
      expect(selected, (added: 0, checked: 129, failed: 0));
      expect(progress.last, (131, 131));
      expect(library.scans, 0);
      expect(library.batches.map((e) => e.length), [128, 3]);
      expect(library.batches.expand((e) => e), selection);
      expect(catalog.requests, urls.reversed);
      library.batches.clear();
      catalog.requests.clear();
      progress.clear();
      final all = await service.refreshAll(
        progress: (current, total) => progress.add((current, total)),
      );
      expect(all, selected);
      expect(progress, List.generate(129, (i) => (i + 1, 129)));
      expect(library.scans, 1);
      expect(library.batches.map((e) => e.length), [128, 1]);
      expect(catalog.requests, urls);
      expect(library.fullLinks, 0);
      expect(library.contentsReads, 0);
      library.batches.clear();
      var cancelled = false;
      final stopped = await service.refreshAll(
        bookIds: ids,
        cancelled: () => cancelled,
        progress: (current, _) => cancelled = current == 128,
      );
      expect(stopped.checked, 128);
      expect(library.batches.single, ids.take(128));
    });

    test('uses the committed receipt and fresh revision even with an older cached link', () async {
      library.staleLink = true;
      // The book has been added, but the link changed before its selected
      // chapters could be queued. Refresh must ignore that stale cache.
      await expectLater(
        service.save(testSource, catalog.current, catalog.chapters),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.issue,
            'stale selection',
            SourceIssue.changed,
          ),
        ),
      );
      final saved = (await library.books()).single;
      expect(queue.adds, isEmpty);
      expect(library.fullLinks, 1);
      library.added = 1;
      expect(await service.refresh(saved.id), 1);
      expect(library.batches.single, [saved.id]);
      expect(library.fullLinks, 1);
      expect(library.contentsReads, 0);
    });

    test('cancellation after lookup stops before HTTP, cancellation during HTTP stops before save', () async {
      final saved = await library.linkSource(testSource.id, catalog.current);
      var cancelled = false;
      library.onTargets = () => cancelled = true;
      await service.refreshAll(cancelled: () => cancelled);
      expect(catalog.requests, isEmpty);
      library.onTargets = null;
      cancelled = false;
      catalog.onDetails = () async {
        cancelled = true;
      };
      expect(await service.refresh(saved.id, cancelled: () => cancelled), 0);
      expect(catalog.requests, [catalog.book.url]);
      expect(library.saves, 0);
      await service.refreshAll(cancelled: () => cancelled);
      expect(library.scans, 1);
      expect(library.batches, hasLength(2));
    });

    test(
      'revocation and a different returned book both block the write',
      () async {
        final saved = await library.linkSource(testSource.id, catalog.current);
        catalog.onDetails = () async {
          await registry.enable(testSource.id, false);
          await registry.enable(testSource.id, true);
        };
        await expectLater(
          service.refresh(saved.id),
          throwsA(isA<SourceFailure>()),
        );
        catalog.onDetails = null;
        catalog.changedUrl = catalog.book.url.resolve('/different');
        await expectLater(
          service.refresh(saved.id),
          throwsA(isA<SourceFailure>()),
        );
        expect(library.saves, 0);
      },
    );

    test(
      'a mismatched source origin is rejected before resolving details',
      () async {
        final saved = await library.linkSource(testSource.id, (
          book: (
            title: 'Book',
            author: 'Writer',
            url: Uri.parse('https://other.example.org/book'),
          ),
          genres: null,
          publicationStatus: null,
          summary: '',
          chapters: catalog.chapters,
        ));
        await expectLater(
          service.refresh(saved.id),
          throwsA(isA<SourceFailure>()),
        );
        expect(catalog.requests, isEmpty);
        expect(library.saves, 0);
      },
    );

    test(
      'a replaced source link cannot trigger a late cover request',
      () async {
        var requests = 0;
        final covers = SourceCovers((_, _) async {
          requests++;
          return Uint8List.fromList([4, 5]);
        });
        final withCovers = SourceLibrary(
          library,
          registry,
          catalog,
          QueueProbe(),
          covers: covers,
        );
        addTearDown(withCovers.dispose);
        final saved = await library.linkSource(testSource.id, catalog.current);
        covers.remember(
          testSource,
          catalog.book.url,
          testSource.base.resolve('/cover.jpg'),
        );
        library.replacedAfterSave = true;
        await withCovers.refresh(saved.id);
        expect(library.saves, 1);
        expect(requests, 0);
        expect(await library.cover(saved.id), isNull);
      },
    );

    test(
      'optional artwork is saved without a full link or contents query',
      () async {
        final covers = SourceCovers(
          (_, _) async => Uint8List.fromList([1, 2, 3]),
        );
        final withCovers = SourceLibrary(
          library,
          registry,
          catalog,
          QueueProbe(),
          covers: covers,
        );
        addTearDown(withCovers.dispose);
        final saved = await library.linkSource(testSource.id, catalog.current);
        covers.remember(
          testSource,
          catalog.book.url,
          testSource.base.resolve('/cover.jpg'),
        );
        expect(await withCovers.refresh(saved.id), 0);
        expect(await library.cover(saved.id), [1, 2, 3]);
        expect(library.fullLinks, 0);
        expect(library.contentsReads, 0);
      },
    );
  });

  test('refresh updates enabled books only and eviction excludes the pending chapter', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final store = QueueProbe();
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final book = await linked.save(source, catalog.current, catalog.chapters);
    expect(store.adds.single.$2, [0, 1]);
    expect(catalog.calls, isEmpty);
    catalog.release.complete();
    await linked.readNow(book.id, 1, () => true);
    await library.linkSource('removed', catalog.current);
    catalog.chapters.add((
      title: 'Later',
      uploadedAtMs: null,
      url: catalog.book.url.resolve('later'),
    ));
    final report = await linked.refreshAll();
    expect(report.added, 1);
    expect(report.failed, 1);
    expect(report.checked, 2);
    expect((await library.linkedBook(book.id))!.details.chapters, hasLength(3));
    await linked.evict(book.id, 0);
    expect(store.excludes.single.$1, book.id);
    expect(store.excludes.single.$2, [0]);
    final chapters = await library.contents(book.id);
    expect(chapters.first.available, isFalse);
    expect(chapters[1].available, isTrue);
    expect(chapters.last.available, isFalse);
  });
  test('add without network, request just one chapter, revoke, then retry and refresh', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final store = QueueProbe();
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final book = await linked.save(source, catalog.current, []);
    expect(book.count, 2);
    expect(catalog.calls, isEmpty);
    expect((await library.contents(book.id)).first.available, isFalse);
    await linked.save(
      source,
      catalog.current,
      [catalog.chapters.last],
      existing: (bookId: book.id, revision: 0),
    );
    expect(store.adds.single.$2, [1]);
    expect(catalog.calls, isEmpty);
    final reading = linked.readNow(book.id, 1, () => true);
    await catalog.started.future;
    await registry.enable(source.id, false);
    catalog.release.complete();
    await expectLater(reading, throwsA(isA<SourceFailure>()));
    expect((await library.contents(book.id)).last.available, isFalse);
    await registry.enable(source.id, true);
    await linked.readNow(book.id, 1, () => true);
    expect(catalog.calls, ['Summer', 'Summer']);
    expect((await library.read(book.id, 1)).text, 'Read Summer');
    await registry.enable(source.id, false);
    await linked.readNow(book.id, 1, () => true);
    expect(catalog.calls, ['Summer', 'Summer']);
    expect((await library.read(book.id, 1)).text, 'Read Summer');
    await registry.enable(source.id, true);
    await linked.save(
      source,
      catalog.current,
      [catalog.chapters.last],
      existing: (bookId: book.id, revision: 0),
    );
    expect(store.adds.last.$2, [1]);
    expect(catalog.calls, hasLength(2));
    catalog.chapters.insert(0, (
      title: 'Winter',
      uploadedAtMs: null,
      url: catalog.book.url.resolve('winter'),
    ));
    expect(await linked.refresh(book.id), 1);
    expect((await library.contents(book.id)).last.title, 'Winter');
    expect((await library.books()).single.count, 3);
    await linked.evict(book.id, 1);
    expect((await library.contents(book.id)).last.available, isFalse);
    expect((await library.contents(book.id))[1].available, isFalse);
  });
}
