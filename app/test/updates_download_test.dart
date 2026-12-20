import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/linked_library.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import 'downloads/queue_probe.dart';
import 'downloads/source_library_test.dart' show Store, TestCatalog;

class _Updates extends PreviewLibrary {
  _Updates() : super(empty: true);

  final store = QueueProbe()
    ..response = const DownloadSnapshot(revision: 1, jobs: [active]);
  final catalog = TestCatalog();
  late final downloads = SourceLibrary(
    this,
    SourceRegistry(Store()),
    catalog,
    store,
  );
  final opened = <int?>[];
  final marks = <(int, int, bool)>[];
  final requests = <int>[];
  final offsets = <int>[];
  final filters = <ActivityFilter>[];
  List<Collection> categories = const [];
  Map<ActivityFilter, List<ChapterActivity>>? customPages;
  Completer<List<ChapterActivity>>? pendingActivity;
  bool failLoad = false;
  int changes = 0;
  int refreshes = 0;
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
      ordinals: [2, mapped ? 7 : 6],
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

  Future<AppStrings> show(
    WidgetTester tester, {
    bool history = false,
    bool narrow = false,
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
                books: [
                  const Book(id: 2, title: 'Tide', author: 'Artist', count: 8),
                  const Book(id: 5, title: 'Vale', author: 'Writer', count: 4),
                ],
                open: (_, index) async => opened.add(index),
                onChanged: () => changes++,
                onRefresh: () async => refreshes++,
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

void main() {
  late _Updates library;
  setUp(() => library = _Updates());
  tearDown(() => library.downloads.dispose());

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

      // Load more paginates inside the active category filter.
      final moreButton = find.text(s.activityMore);
      await tester.scrollUntilVisible(
        moreButton,
        600,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(moreButton);
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.category(1));
      expect(library.offsets.last, 60);

      // Refresh preserves the active category filter.
      await tester.tap(find.byTooltip(s.refresh));
      await tester.pumpAndSettle();
      expect(library.refreshes, 1);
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
      await tester.tap(find.byTooltip(s.refresh));
      await tester.pumpAndSettle();
      expect(library.filters.last, const ActivityFilter.all());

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
      await tester.pumpAndSettle();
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
}
