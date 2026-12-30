import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/linked_library.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/downloads/presentation/downloads_page.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/activity_page.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import 'downloads/queue_probe.dart';
import 'downloads/source_library_test.dart' show Store, TestCatalog;

class _Updates extends PreviewLibrary {
  _Updates({QueueProbe? queue})
    : store =
          queue ??
          (QueueProbe()
            ..response = const DownloadSnapshot(revision: 1, jobs: [active])),
      super(empty: true);

  final QueueProbe store;
  final catalog = TestCatalog();
  late final downloads = SourceLibrary(
    this,
    SourceRegistry(Store()),
    catalog,
    store,
  );
  final opened = <int?>[];
  final marks = <(int, int, bool)>[];
  final batchChanges = <(int, List<int>, bool?, bool?)>[];
  final requests = <int>[];
  final offsets = <int>[];
  final filters = <ActivityFilter>[];
  final selectionEvents = <bool>[];
  List<Collection> categories = const [];
  Map<ActivityFilter, List<ChapterActivity>>? customPages;
  Map<int, List<int>> linkedOrdinals = const {};
  Completer<List<ChapterActivity>>? pendingActivity;
  bool failLoad = false;
  bool failClearUpdates = false;
  int? failChangeBook;
  int clearedUpdates = 0;
  int changes = 0;
  int refreshes = 0;
  final refreshedBooks = <List<int>>[];
  bool mapped = true;
  Completer<void>? wait;

  @override
  Future<List<Collection>> collections() async => categories;

  @override
  Future<LinkedBook?> linkedBook(int id) async {
    requests.add(id);
    await wait?.future;
    return LinkedBook(
      sourceId: 'shelf',
      details: catalog.current,
      ordinals: linkedOrdinals[id] ?? [2, mapped ? 7 : 6],
    );
  }

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    offsets.add(offset);
    filters.add(filter);
    if (pendingActivity != null) return pendingActivity!.future;
    if (failLoad) throw StateError('failed refresh');
    if (customPages != null) {
      return (customPages![filter] ?? const [])
          .skip(offset)
          .take(limit)
          .toList();
    }
    return [
      for (final index in [7, 2])
        (
          bookId: 2,
          index: index,
          time: 1000.0,
          title: 'Echo',
          available: index == 2,
          wasRead: index == 2,
        ),
    ];
  }

  @override
  Future<void> markRead(int id, int index, bool value) async {
    marks.add((id, index, value));
  }

  @override
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  }) async {
    if (bookId == failChangeBook) throw StateError('Change failed');
    batchChanges.add((bookId, List<int>.from(indices), read, bookmarked));
    return indices.length;
  }

  @override
  Future<void> clearUpdates() async {
    if (failClearUpdates) throw StateError('private-clear-error');
    clearedUpdates++;
    customPages = const {};
  }

  Future<AppStrings> show(
    WidgetTester tester, {
    bool history = false,
    bool narrow = false,
    int revision = 0,
  }) async {
    if (narrow) {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    await tester.pumpWidget(
      DownloadScope(
        downloads: downloads,
        child: MaterialApp(
          locale: Locale(narrow ? 'ar' : 'en'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          theme: ReaderDesign.theme(
            Palette.system,
            narrow ? Brightness.dark : Brightness.light,
          ),
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: narrow ? const Size(320, 800) : const Size(800, 600),
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: ActivityPage(
                library: this,
                history: history,
                revision: revision,
                books: [
                  const Book(id: 2, title: 'Tide', author: 'Artist', count: 8),
                  const Book(id: 5, title: 'Vale', author: 'Writer', count: 4),
                ],
                open: (_, index) async => opened.add(index),
                onChanged: () => changes++,
                onRefresh: () async => refreshes++,
                onRefreshBooks: (ids) async => refreshedBooks.add(ids.toList()),
                onSelectionChanged: selectionEvents.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(ActivityPage)).l10n;
  }
}

class _ReviewedUpdates extends _Updates
    implements ActivityWindowRepository, UpdateDismissalRepository {
  _ReviewedUpdates(QueueProbe queue) : super(queue: queue);

  final dismissed = <List<ReviewedUpdate>>[];

  @override
  Future<void> dismissReviewedUpdates(List<ReviewedUpdate> entries) async {
    dismissed.add(List.of(entries));
  }

  List<ReviewedUpdate> reviews = const [
    (bookId: 2, index: 7, revision: 'seven', bookmarked: true),
    (bookId: 2, index: 2, revision: 'two', bookmarked: false),
  ];

  @override
  Future<ActivityWindow> activityWindow({
    required bool history,
    required int offset,
    required int limit,
    required ActivityFilter filter,
  }) async => (
    events: await activity(
      history: history,
      offset: offset,
      limit: limit,
      filter: filter,
    ),
    updates: reviews,
    books: const [
      Book(id: 2, title: 'Tide', author: 'Artist', count: 8),
      Book(id: 5, title: 'Vale', author: 'Writer', count: 4),
    ],
    hasNextPage: false,
  );

  @override
  Future<ActivityClearPreview> previewActivityClear({required bool history}) =>
      fail('unexpected clear preview');

  @override
  Future<void> clearActivityReviewed(ActivityClearPreview preview) =>
      fail('unexpected clear');

  @override
  Future<void> changeReviewedUpdates(
    List<ReviewedUpdate> entries, {
    bool? read,
    bool? bookmarked,
  }) => fail('unexpected flag change');
}

void main() {
  testWidgets('Updates reconciles a partially applied multi-book edit', (
    tester,
  ) async {
    final library = _Updates()..failChangeBook = 5;
    addTearDown(library.downloads.dispose);
    library.customPages = {
      const ActivityFilter.all(): [
        for (final id in [2, 5])
          (
            bookId: id,
            index: 0,
            time: 1000.0 - id,
            title: 'Chapter $id',
            available: false,
            wasRead: false,
          ),
      ],
    };
    final s = await library.show(tester);
    final boxes = find.byType(Checkbox);
    await tester.tap(boxes.first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(s.selectAll));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '2'), findsOneWidget);
    final loads = library.offsets.length;
    await tester.tap(find.byTooltip(s.bookmark));
    await tester.pumpAndSettle();

    expect(find.text(s.activityChapterFailed), findsOneWidget);
    expect(library.batchChanges.single.$1, 2);
    expect(library.batchChanges.single.$4, isTrue);
    expect(library.selectionEvents, [true, false]);
    expect(library.changes, 1);
    expect(library.offsets.skip(loads), [0]);
  });

  late _Updates library;
  setUp(() => library = _Updates());
  tearDown(() => library.downloads.dispose());

  testWidgets(
    'Back from Updates removal keeps selected rows until a review changes',
    (tester) async {
      final feed = _ReviewedUpdates(ReviewedQueueProbe());
      library = feed;
      final s = await feed.show(tester);
      final boxes = find.byType(Checkbox);
      final dismiss = find.byTooltip(s.activityDismissUpdates);
      for (final index in [0, 1]) {
        await tester.tap(boxes.at(index));
        await tester.pumpAndSettle();
      }
      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      expect(
        find.text(s.activityDismissUpdatesDetail(s.formatNumber(2))),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.widgetList<Checkbox>(boxes).map((b) => b.value), [
        true,
        true,
      ]);
      expect(feed.selectionEvents, [true]);
      expect(feed.dismissed, isEmpty);
      expect(feed.changes, 0);

      // The two Echo rows are unchanged except for the second review token.
      final kept = feed.reviews.first;
      feed.reviews = [
        kept,
        (bookId: 2, index: 2, revision: 'replacement', bookmarked: false),
      ];
      await feed.show(tester, revision: 1);
      expect(tester.widgetList<Checkbox>(boxes).map((b) => b.value), [
        true,
        false,
      ]);
      expect(find.text(s.bookFlowActivityChanged), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      expect(
        find.text(s.activityDismissUpdatesDetail(s.formatNumber(1))),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, s.remove));
      await tester.pumpAndSettle();
      expect(feed.dismissed.single, [kept]);
      expect(feed.selectionEvents, [true, false]);
      expect(feed.changes, 1);
      expect(feed.clearedUpdates, 0);
    },
  );

  testWidgets('a stale Updates row never retries by ordinal', (tester) async {
    final store = ReviewedQueueProbe()..stale = true;
    final feed = _ReviewedUpdates(store);
    library = feed;
    final s = await feed.show(tester);
    await tester.tap(find.byTooltip(s.download));
    await tester.pumpAndSettle();
    expect(store.reviewed.single, [feed.reviews.first]);
    expect(store.adds, isEmpty);
    expect(store.starts, 0);
    expect(feed.offsets, [0, 0]);
    expect(find.text(s.downloadChanged), findsOneWidget);
  });

  testWidgets('missing review data blocks both Updates download actions', (
    tester,
  ) async {
    final store = ReviewedQueueProbe();
    final feed = _ReviewedUpdates(store)..reviews = const [];
    library = feed;
    final s = await feed.show(tester);
    await tester.tap(find.byTooltip(s.download));
    await tester.pumpAndSettle();
    expect(find.text(s.workflowUpdateReviewRequired), findsOneWidget);
    await tester.tap(find.byTooltip(s.activityDownloadUpdates));
    await tester.pumpAndSettle();
    expect(feed.requests, isEmpty);
    expect(store.reviewed, isEmpty);
    expect(store.adds, isEmpty);
  });

  testWidgets(
    'Download All submits exact reviewed rows per book in feed order',
    (tester) async {
      final store = ReviewedQueueProbe()
        ..response = const DownloadSnapshot(revision: 4, wakeAfterMs: 200);
      final feed = _ReviewedUpdates(store)
        ..reviews = const [
          (bookId: 2, index: 2, revision: 'two', bookmarked: false),
          (bookId: 5, index: 0, revision: 'other', bookmarked: false),
          (bookId: 2, index: 7, revision: 'seven', bookmarked: true),
        ]
        ..linkedOrdinals = {
          2: [2, 7],
          5: [0, 1],
        };
      library = feed;
      feed.customPages = {
        const ActivityFilter.all(): [
          for (final (id, index) in [(2, 7), (5, 0), (2, 2)])
            (
              bookId: id,
              index: index,
              time: 1000.0,
              title: 'Row $id-$index',
              available: false,
              wasRead: false,
            ),
        ],
      };
      final s = await feed.show(tester);
      await tester.tap(find.byTooltip(s.activityDownloadUpdates));
      await tester.pumpAndSettle();
      expect(store.reviewed, [
        [feed.reviews[2], feed.reviews[0]],
        [feed.reviews[1]],
      ]);
      expect(store.adds, isEmpty);
      expect(store.starts, 2);
      expect(feed.downloads.queue.revision, 4);
    },
  );

  testWidgets(
    'Updates queues one exact missing ordinal and keeps reader actions',
    (tester) async {
      final s = await library.show(tester);
      final download = find.byTooltip(s.download);
      expect(download, findsOneWidget);
      expect(library.requests, isEmpty);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(s.offline))),
        findsOneWidget,
      );
      await tester.tap(find.text('Echo').last);
      await tester.tap(find.text('Echo').first);
      await tester.longPress(find.text('Echo').last);
      expect(library.opened, [2, null, null]);
      await tester.tap(find.byTooltip(s.markAsRead));
      await tester.pumpAndSettle();
      expect(library.marks, [(2, 7, true)]);
      final added = Completer<DownloadSnapshot>();
      library.store.onAdd = () => added.future;
      final target = tester.getCenter(download);
      await tester.tap(download);
      await tester.tap(download);
      await tester.pump();
      await tester.tapAt(target);
      expect(library.requests, [2]);
      expect(library.store.adds.single.$1, 2);
      expect(library.store.adds.single.$2, [7]);
      expect(library.store.selections, isEmpty);
      expect(library.opened, [2, null, null]);
      added.complete(library.store.response);
      await tester.pumpAndSettle();
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
      expect(library.changes, 1);
      expect(download, findsNothing);
      await tester.tap(find.byTooltip(s.downloads));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(library.store.adds, hasLength(1));
      await tester.pageBack();
      await tester.pumpAndSettle();
      library.store.response = const DownloadSnapshot(revision: 2);
      await library.downloads.queue.load();
      await tester.pumpAndSettle();
      expect(library.changes, 2);
      expect(download, findsOneWidget);
    },
  );

  testWidgets('a replacement job with the same totals retires the old row', (
    tester,
  ) async {
    const job = DownloadJob(
      bookId: 2,
      title: 'Tide',
      total: 1,
      completed: 0,
      state: DownloadState.queued,
    );
    final store = PendingQueueProbe()
      ..response = const DownloadSnapshot(revision: 1, jobs: [job])
      ..lookup = () async => {7};
    library = _Updates(queue: store)
      ..customPages = {
        const ActivityFilter.all(): [
          for (final index in [7, 2])
            (
              bookId: 2,
              index: index,
              time: 1000.0 + index,
              title: 'Chapter $index',
              available: false,
              wasRead: false,
            ),
        ],
      };
    final s = await library.show(tester);
    final download = find.byTooltip(s.download);
    await tester.tap(download.first);
    await tester.pumpAndSettle();
    expect(download, findsOneWidget);
    // The first job left the queue between observations.
    store.response = const DownloadSnapshot(revision: 3, jobs: [job]);
    store.lookup = () async => {2};
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(store.adds.map((entry) => entry.$2.single), [7, 2]);
    expect(store.reads, [2, 2]);
    expect(download, findsOneWidget);
    expect(library.changes, 1);
    expect(store.actions, isEmpty);
  });

  testWidgets('Updates retires a finished chapter while its book still runs', (
    tester,
  ) async {
    final store = PendingQueueProbe()
      ..response = const DownloadSnapshot(revision: 1, jobs: [active])
      ..lookup = () async => {2, 7};
    library = _Updates(queue: store);
    final s = await library.show(tester);
    final download = find.byTooltip(s.download);
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(download, findsNothing);
    expect(store.reads, [2]);
    final queue = library.downloads.queue;
    store.response = const DownloadSnapshot(
      revision: 2,
      jobs: [active, failed],
    );
    await queue.load();
    await tester.pumpAndSettle();
    expect(store.reads, [2]);
    final old = Completer<Set<int>>();
    store.lookup = () => old.future;
    const progressed = DownloadJob(
      bookId: 2,
      title: 'Tide',
      total: 3,
      completed: 2,
      state: DownloadState.queued,
    );
    store.response = const DownloadSnapshot(revision: 3, jobs: [progressed]);
    await queue.load();
    await tester.pump();
    expect(store.reads, [2, 2]);
    store.lookup = () async => {2, 7};
    store.response = const DownloadSnapshot(revision: 4, jobs: [active]);
    await queue.load();
    await tester.pumpAndSettle();
    old.complete({2});
    await tester.pumpAndSettle();
    expect(download, findsNothing);
    expect(library.changes, 0);
    store.lookup = () async => {2};
    store.response = const DownloadSnapshot(revision: 5, jobs: [progressed]);
    await queue.load();
    await tester.pumpAndSettle();
    expect(library.changes, 1);
    expect(download, findsOneWidget);
    expect(store.adds, hasLength(1));
    expect(store.actions, isEmpty);
  });

  testWidgets(
    'missing source mapping and refused queue admission can be retried',
    (tester) async {
      library.mapped = false;
      final s = await library.show(tester);
      final download = find.byTooltip(s.download);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds, isEmpty);
      expect(find.text(s.downloadUnavailable), findsOneWidget);
      library.mapped = true;
      library.store.onAdd = () async =>
          throw const DownloadException(DownloadIssue.limit);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(find.text(s.downloadLimit), findsOneWidget);
      expect(find.text(s.downloadQueuedChapters(1)), findsNothing);
      library.store.onAdd = null;
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds, hasLength(2));
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
    },
  );

  testWidgets(
    'an absent job never claims a queued chapter and refreshes the row',
    (tester) async {
      library.store.response = const DownloadSnapshot(revision: 2);
      final s = await library.show(tester);
      await tester.tap(find.byTooltip(s.download));
      await tester.pumpAndSettle();
      expect(library.store.adds.single.$2, [7]);
      expect(find.text(s.downloadQueuedChapters(1)), findsNothing);
      expect(library.changes, 1);
    },
  );

  testWidgets('a late source lookup cannot queue from History', (tester) async {
    library.wait = Completer<void>();
    final s = await library.show(tester);
    await tester.tap(find.byTooltip(s.download));
    await tester.pump();
    expect(library.requests, [2]);
    await library.show(tester, history: true);
    library.wait!.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip(s.download), findsNothing);
    expect(find.byTooltip(s.activityRemove), findsNWidgets(2));
    expect(library.store.adds, isEmpty);
    expect(library.changes, 0);
  });

  testWidgets(
    'Arabic Updates keeps the download action reachable at 320 dp and 2x',
    (tester) async {
      final s = await library.show(tester, narrow: true);
      final download = find.byTooltip(s.download);
      expect(Directionality.of(tester.element(download)), TextDirection.rtl);
      expect(
        tester.getSize(download).shortestSide,
        greaterThanOrEqualTo(Space.target),
      );
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds.single.$2, [7]);
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('retry after a failed Updates refresh starts at the first page', (
    tester,
  ) async {
    final s = await library.show(tester);
    library.failLoad = true;
    await library.show(tester);
    expect(find.text(s.retry), findsOneWidget);
    expect(find.byTooltip(s.download), findsNothing);
    library.failLoad = false;
    await tester.tap(find.text(s.retry));
    await tester.pumpAndSettle();
    expect(library.offsets, [0, 0, 0]);
    expect(find.text(s.retry), findsNothing);
    expect(find.text('Echo'), findsNWidgets(2));
  });

  testWidgets(
    'Updates category menu filters before paging, preserves on refresh, resets on delete, and hides on History',
    (tester) async {
      final now = DateTime.now();
      final today = now.millisecondsSinceEpoch / 1000;
      final yesterday =
          DateTime(now.year, now.month, now.day - 1).millisecondsSinceEpoch /
          1000;
      library.categories = const [
        Collection(1, 'Fantasy'),
        Collection(2, 'Empty Shelf'),
      ];
      library.customPages = {
        const ActivityFilter.all(): [
          for (var i = 0; i < 60; i++)
            (
              bookId: 5,
              index: i,
              time: today,
              title: 'Filler $i',
              available: true,
              wasRead: false,
            ),
        ],
        const ActivityFilter.category(1): [
          for (var i = 0; i < 61; i++)
            (
              bookId: 2,
              index: i == 0 ? 7 : i,
              time: i == 0 ? today : yesterday,
              title: i == 0 ? 'BeyondPageOne' : 'Archived $i',
              available: false,
              wasRead: false,
            ),
        ],
        const ActivityFilter.uncategorized(): [
          (
            bookId: 5,
            index: 1,
            time: yesterday,
            title: 'Loose Chapter',
            available: true,
            wasRead: false,
          ),
        ],
        const ActivityFilter.category(2): const [],
      };
      await library.assign(1, 2, true);
      final s = await library.show(tester);
      expect(find.text('BeyondPageOne'), findsNothing);

      // Select Fantasy: match beyond unfiltered page 1 appears immediately with day headers.
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pumpAndSettle();
      expect(find.text(s.activityAllCategories), findsOneWidget);
      expect(find.text(s.categoryRuleUncategorized), findsOneWidget);
      expect(find.text('Fantasy'), findsOneWidget);
      await tester.tap(find.text('Fantasy'));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.category(1));
      expect(library.offsets.last, 0);
      expect(find.text('BeyondPageOne'), findsOneWidget);
      expect(find.text(s.today), findsOneWidget);
      expect(find.text(s.yesterday), findsOneWidget);

      // Scrolling near the end now requests the next page automatically.
      final nextPage = find.text('Archived 60');
      expect(nextPage, findsNothing);
      final beforePaging = library.offsets.length;
      await tester.scrollUntilVisible(
        nextPage,
        400,
        scrollable: find
            .descendant(
              of: find.byType(RefreshIndicator),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(nextPage, findsOneWidget);
      expect(library.offsets.length, beforePaging + 1);
      expect(library.filters.last, const ActivityFilter.category(1));
      expect(library.offsets.last, 60);

      // Refresh preserves the active category filter.
      await tester.tap(find.byTooltip(s.refresh));
      await tester.pumpAndSettle();
      expect(library.refreshes, 0);
      expect(library.refreshedBooks, [
        [2],
      ]);
      expect(library.filters.last, const ActivityFilter.category(1));
      expect(library.offsets.last, 0);

      // Empty filtered category offers a reset button back to All categories.
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Empty Shelf'));
      await tester.pumpAndSettle();
      expect(find.text(s.activityFilteredUpdatesHint), findsOneWidget);
      await tester.tap(find.text(s.activityAllCategories));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.all());

      // Uncategorized filter works.
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(s.categoryRuleUncategorized));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.uncategorized());
      expect(find.text('Loose Chapter'), findsOneWidget);

      // Deleting the active category resets cleanly to All categories.
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fantasy'));
      await tester.pumpAndSettle();
      library.categories = const [Collection(2, 'Empty Shelf')];
      await library.deleteCollection(1);
      await tester.tap(find.byTooltip(s.refresh));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.all());
      expect(library.refreshedBooks, [
        [2],
      ]);
      await tester.tap(find.byTooltip(s.refresh));
      await tester.pumpAndSettle();
      expect(library.refreshes, 1);

      // History does not show the Updates category filter button.
      await library.show(tester, history: true);
      expect(find.byTooltip(s.activityFilterCategory), findsNothing);
    },
  );

  testWidgets(
    'switching category cancels stale activity loads and pending row downloads',
    (tester) async {
      library.categories = const [Collection(1, 'Fantasy')];
      library.wait = Completer<void>();
      final s = await library.show(tester);

      // Start download on row 7, then switch category before linkedBook completes.
      await tester.tap(find.byTooltip(s.download));
      await tester.pump();
      expect(library.requests, [2]);

      final staleFetch = Completer<List<ChapterActivity>>();
      library.pendingActivity = staleFetch;
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fantasy'));
      await tester.pump();
      expect(library.filters.last, const ActivityFilter.category(1));

      // Finish the old download lookup: must NOT queue.
      library.wait!.complete();
      await tester.pump();
      expect(library.store.adds, isEmpty);

      // Switch to Uncategorized with a fresh response, then complete stale Fantasy fetch.
      library.pendingActivity = null;
      library.customPages = {
        const ActivityFilter.uncategorized(): [
          (
            bookId: 5,
            index: 0,
            time: 1000.0,
            title: 'FreshUncat',
            available: true,
            wasRead: false,
          ),
        ],
      };
      await tester.tap(find.byTooltip(s.activityFilterCategory));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(s.categoryRuleUncategorized));
      await tester.pump();
      expect(library.filters.last, const ActivityFilter.uncategorized());
      await tester.pumpAndSettle();
      expect(find.text('FreshUncat'), findsOneWidget);
      staleFetch.complete([
        (
          bookId: 2,
          index: 0,
          time: 1000.0,
          title: 'StaleFantasy',
          available: false,
          wasRead: false,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('FreshUncat'), findsOneWidget);
      expect(find.text('StaleFantasy'), findsNothing);
      expect(library.store.adds, isEmpty);
    },
  );

  testWidgets(
    'narrow Arabic RTL Updates filter menu handles long category names at 2x',
    (tester) async {
      library.categories = const [
        Collection(
          1,
          'تصنيف طويل جداً لاختبار التوافق مع الشاشات الضيقة والنص العربي',
        ),
      ];
      final s = await library.show(tester, narrow: true);
      final filterButton = find.byTooltip(s.activityFilterCategory);
      expect(filterButton, findsOneWidget);
      expect(
        Directionality.of(tester.element(filterButton)),
        TextDirection.rtl,
      );
      expect(
        tester.getSize(filterButton).shortestSide,
        greaterThanOrEqualTo(Space.target),
      );
      await tester.tap(filterButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.categoryRuleUncategorized));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.uncategorized());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Updates selection supports Select All, Invert, Between, bulk download across books, and bulk chapter edits',
    (tester) async {
      library.store.response = const DownloadSnapshot(
        revision: 1,
        jobs: [
          active,
          DownloadJob(
            bookId: 5,
            title: 'Vale',
            total: 1,
            completed: 0,
            state: DownloadState.queued,
          ),
        ],
      );
      library.linkedOrdinals = {
        2: [0, 1],
        5: [0, 9],
      };
      library.customPages = {
        const ActivityFilter.all(): const [
          (
            bookId: 2,
            index: 0,
            time: 1000.0,
            title: 'B2-C0',
            available: false,
            wasRead: false,
          ),
          (
            bookId: 2,
            index: 1,
            time: 999.0,
            title: 'B2-C1',
            available: false,
            wasRead: true,
          ),
          (
            bookId: 5,
            index: 0,
            time: 998.0,
            title: 'B5-C0',
            available: false,
            wasRead: false,
          ),
          (
            bookId: 5,
            index: 2,
            time: 997.0,
            title: 'B5-Unmapped',
            available: false,
            wasRead: false,
          ),
        ],
      };
      final s = await library.show(tester);
      final boxes = find.byType(Checkbox);
      expect(boxes, findsNWidgets(4));

      // Select first and third rows, then Select Between fills row 2 as well.
      await tester.tap(boxes.at(0));
      await tester.pumpAndSettle();
      expect(library.selectionEvents, [true]);
      await tester.tap(boxes.at(2));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(s.selectBetween));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '3'), findsOneWidget);

      // Invert leaves only row 4; Select All selects all 4.
      await tester.tap(find.byTooltip(s.invertSelection));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '1'), findsOneWidget);
      await tester.tap(find.byTooltip(s.selectAll));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '4'), findsOneWidget);

      // Bulk download checks each book once and skips unmapped chapter 2 of book 5.
      await tester.tap(find.byTooltip(s.download));
      await tester.pumpAndSettle();
      expect(library.requests, [2, 5]);
      expect(library.store.adds, hasLength(2));
      expect(library.store.adds[0].$1, 2);
      expect(library.store.adds[0].$2, [0, 1]);
      expect(library.store.adds[1].$1, 5);
      expect(library.store.adds[1].$2, [0]);
      expect(
        find.text('${s.downloadQueuedChapters(3)}\n${s.downloadUnavailable}'),
        findsOneWidget,
      );
      expect(library.selectionEvents.last, isFalse);

      // Wait for the download confirmation snackbar to clear the bottom bar.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Select in reverse and check that edits still follow the displayed rows.
      await tester.tap(boxes.at(2));
      await tester.pumpAndSettle();
      await tester.tap(boxes.at(0));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(s.bookmark));
      await tester.pumpAndSettle();
      expect(library.batchChanges, hasLength(2));
      expect(library.batchChanges[0].$1, 2);
      expect(library.batchChanges[0].$2, [0]);
      expect(library.batchChanges[0].$3, isNull);
      expect(library.batchChanges[0].$4, isTrue);
      expect(library.batchChanges[1].$1, 5);
      expect(library.batchChanges[1].$2, [0]);
      expect(library.batchChanges[1].$3, isNull);
      expect(library.batchChanges[1].$4, isTrue);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await tester.tap(boxes.at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(s.markAsUnread));
      await tester.pumpAndSettle();
      expect(library.batchChanges.last.$1, 2);
      expect(library.batchChanges.last.$2, [1]);
      expect(library.batchChanges.last.$3, isFalse);
      expect(library.batchChanges.last.$4, isNull);
    },
  );

  testWidgets(
    'Updates toolbar Download All and Clear Updates confirmation/error handling',
    (tester) async {
      final s = await library.show(tester);
      // Toolbar Download All queues the single missing chapter (index 7 of book 2).
      await tester.tap(find.byTooltip(s.activityDownloadUpdates));
      await tester.pumpAndSettle();
      expect(library.store.adds.single.$1, 2);
      expect(library.store.adds.single.$2, [7]);
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);

      Future<void> openClearUpdates() async {
        await tester.tap(find.byTooltip(s.moreOptions));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.activityClearUpdates));
        await tester.pumpAndSettle();
        expect(find.text(s.activityClearUpdatesTitle), findsOneWidget);
        expect(find.text(s.activityClearUpdatesDetail), findsOneWidget);
      }

      // Cancel Clear Updates leaves items intact.
      await openClearUpdates();
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(library.clearedUpdates, 0);
      expect(find.text('Echo'), findsNWidgets(2));

      // Failure shows safe localized message without raw exception text.
      library.failClearUpdates = true;
      await openClearUpdates();
      await tester.tap(find.text(s.clear));
      await tester.pumpAndSettle();
      expect(find.text(s.activityUpdatesClearFailed), findsOneWidget);
      expect(find.textContaining('private-clear-error'), findsNothing);
      expect(library.clearedUpdates, 0);
      expect(find.text('Echo'), findsNWidgets(2));

      // Confirm Clear Updates empties the feed.
      library.failClearUpdates = false;
      await openClearUpdates();
      await tester.tap(find.text(s.clear));
      await tester.pumpAndSettle();
      expect(library.clearedUpdates, 1);
      expect(find.text(s.activityNoUpdates), findsOneWidget);
    },
  );

  testWidgets(
    'narrow Arabic RTL Updates selection bar and bulk actions avoid overflow at 2x',
    (tester) async {
      final s = await library.show(tester, narrow: true);
      final boxes = find.byType(Checkbox);
      await tester.tap(boxes.first);
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.deselectAll), findsOneWidget);
      expect(find.byTooltip(s.selectAll), findsOneWidget);
      expect(find.byTooltip(s.bookmark), findsOneWidget);
      expect(find.byTooltip(s.markAsRead), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip(s.deselectAll));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
