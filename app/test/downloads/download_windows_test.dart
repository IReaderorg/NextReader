import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/downloads/presentation/downloads_page.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/domain/shelf/shelf_queries.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import 'queue_probe.dart';
import 'source_library_test.dart' show Store, TestCatalog;

class _CompletedLibrary extends PreviewLibrary {
  _CompletedLibrary()
    : super.fromBooks([
        for (var id = 1; id <= 500; id++)
          Book(id: id, title: 'Book $id', author: 'A', count: 2, downloaded: 1),
      ]);

  final gates = <Completer<void>>[];
  Completer<void>? holdLookup;
  bool empty = false;
  int queries = 0;
  int pages = 0;

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    queries++;
    if (gates.isNotEmpty) await gates.removeAt(0).future;
    if (empty) {
      return const ShelfSnapshot(
        category: 0,
        libraryCount: 500,
        tabs: [],
        ids: [],
        items: [],
      );
    }
    return super.queryShelf(view, search: search, limit: limit);
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    pages++;
    if (holdLookup case final hold?) await hold.future;
    return super.shelfPage(ids);
  }
}

class _ChangedCoverPage extends PreviewLibrary {
  _ChangedCoverPage() : super(empty: true);
  final requests = <List<int>>[];

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    requests.add(ids);
    final stale = requests.length == 1;
    return [
      for (final id in ids)
        Book(
          id: id,
          title: stale && id == ids.last ? 'Replaced' : 'Book $id',
          author: stale ? 'Previous' : 'Current',
          count: 2,
        ),
    ];
  }
}

Future<SourceLibrary> _mount(
  WidgetTester tester,
  PreviewLibrary library,
  QueueProbe store, {
  List<int>? opened,
}) async {
  final service = SourceLibrary(
    library,
    SourceRegistry(Store()),
    TestCatalog(),
    store,
  );
  addTearDown(service.dispose);
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: DownloadScope(
        downloads: service,
        onOpenBook: (_, row) async {
          if (opened == null) fail('No book should open');
          opened.add(row.id);
        },
        child: MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: const DownloadsPage(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  return service;
}

void main() {
  testWidgets('a mismatched queue page cannot seed a partial cover cache', (
    tester,
  ) async {
    final library = _ChangedCoverPage();
    final store = QueueProbe()
      ..response = DownloadSnapshot(
        revision: 1,
        jobs: [
          for (final id in [1, 2])
            DownloadJob(
              bookId: id,
              title: 'Book $id',
              total: 2,
              completed: 0,
              state: DownloadState.paused,
            ),
        ],
      );
    await _mount(tester, library, store);
    expect(library.requests, hasLength(2));
    for (final request in library.requests) {
      expect(request, unorderedEquals([1, 2]));
    }
    final covers = tester.widgetList<BookCover>(find.byType(BookCover));
    expect(covers.map((cover) => cover.book.author), ['Current', 'Current']);
    expect(store.actions, isEmpty);
    expect(store.starts, 0);
  });

  testWidgets(
    'Completed retires a lookup across two privacy changes in one frame',
    (tester) async {
      final library = _CompletedLibrary();
      final opened = <int>[];
      await _mount(tester, library, QueueProbe(), opened: opened);
      final context = tester.element(find.byType(DownloadsPage));
      final settings = context
          .getInheritedWidgetOfExactType<ReadingScope>()!
          .notifier!;
      await tester.tap(find.text(context.l10n.downloaded));
      await tester.pumpAndSettle();
      final hold = library.holdLookup = Completer<void>();
      await tester.tap(find.byType(ListTile).first);
      await tester.pump();
      expect(library.pages, 1);
      await settings.update(incognito: true);
      await settings.update(incognito: false);
      hold.complete();
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      library.holdLookup = null;
      await tester.tap(find.byType(ListTile).first);
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
    },
  );

  for (final removed in [true, false]) {
    testWidgets(
      'Completed rechecks a delayed open after refresh (removed $removed)',
      (tester) async {
        final library = _CompletedLibrary();
        final store = QueueProbe();
        final opened = <int>[];
        final service = await _mount(tester, library, store, opened: opened);
        final s = tester.element(find.byType(DownloadsPage)).l10n;
        await tester.tap(find.text(s.downloaded));
        await tester.pumpAndSettle();
        final hold = library.holdLookup = Completer<void>();
        await tester.tap(find.byType(ListTile).first);
        await tester.pump();
        expect(library.pages, 1);
        library.empty = removed;
        store.response = const DownloadSnapshot(revision: 1);
        await service.queue.load();
        await tester.pumpAndSettle();
        expect(library.queries, 2);
        hold.complete();
        await tester.pumpAndSettle();
        expect(opened, hasLength(removed ? 0 : 1));
        expect(library.pages, 1);
      },
    );
  }

  for (final fails in [false, true]) {
    testWidgets(
      'Completed keeps its loaded page across a superseded ${fails ? "failure" : "result"}',
      (tester) async {
        final library = _CompletedLibrary();
        final store = QueueProbe();
        final service = await _mount(tester, library, store);
        final s = tester.element(find.byType(DownloadsPage)).l10n;
        await tester.tap(find.text(s.downloaded));
        await tester.pumpAndSettle();
        final list = find.byKey(const PageStorageKey('downloaded-books'));
        final scroll = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        tester.state<ScrollableState>(scroll.first).position.jumpTo(9000);
        await tester.pumpAndSettle();
        final loaded = library.pages;
        expect(loaded, greaterThan(0));
        final first = Completer<void>();
        final latest = Completer<void>();
        library.gates.addAll([first, latest]);
        for (var revision = 1; revision <= 8; revision++) {
          store.response = DownloadSnapshot(revision: revision);
          await service.queue.load();
          await tester.pump();
        }
        expect(library.queries, 2);
        if (fails) {
          first.completeError(const StaleShelf());
        } else {
          first.complete();
        }
        await tester.pumpAndSettle();
        expect(library.queries, 3);
        expect(list, findsOneWidget);
        expect(library.pages, loaded);
        latest.complete();
        await tester.pumpAndSettle();
        expect(library.pages, greaterThan(loaded));
        expect(library.queries, 3);
        expect(store.actions, isEmpty);
        expect(store.starts, 0);
      },
    );
  }
}
