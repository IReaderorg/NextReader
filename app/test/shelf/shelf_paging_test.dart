import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/navigation.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/features/library/domain/shelf/shelf_queries.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/library/presentation/book_viewport.dart';
import 'package:omnira/features/library/presentation/shelf.dart';
import 'package:omnira/features/library/presentation/shelf_tile.dart';
import 'package:omnira/features/library/presentation/shelf_pages.dart';
import 'package:omnira/app.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart' show tapVisible;
import '../support/category_rules_fixture.dart';

class _ObservedShelf extends PreviewLibrary {
  _ObservedShelf();
  _ObservedShelf.large({bool varied = false})
    : super.fromBooks(_books(varied: varied));
  int fullReads = 0;
  int queries = 0;
  int staleReads = 0;
  int failedReads = 0;
  Completer<void>? holdPage;
  int? rejectCategory;
  List<List<int>> pages = [];
  final searches = <String>[];
  final waiting = Completer<ShelfSnapshot>();
  List<int>? selected;
  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) {
    queries++;
    if (view.category == rejectCategory) {
      rejectCategory = null;
      throw StateError('internal');
    }
    if (search != null && search.isNotEmpty) searches.add(search);
    if (search == 'old') return waiting.future;
    return super.queryShelf(view, search: search, limit: limit);
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) {
    pages.add(ids);
    if (failedReads > 0) {
      failedReads--;
      throw StateError('private page error');
    }
    if (staleReads > 0) {
      staleReads--;
      throw const StaleShelf();
    }
    if (holdPage case final hold?) {
      return hold.future.then((_) => super.shelfPage(ids));
    }
    return super.shelfPage(ids);
  }

  @override
  Future<String?> markShelfRead(List<int> ids, bool read) async {
    selected = ids;
    return null;
  }

  @override
  Future<List<Book>> books() {
    fullReads++;
    return super.books();
  }
}

List<Book> _books({required bool varied}) => List.generate(
  10000,
  (i) => Book(
    id: i + 1,
    title: 'Book ${i.toString().padLeft(5, '0')}',
    author: 'Tester',
    count: varied && i.isOdd ? 2 : 1,
    downloaded: varied && i.isEven ? 1 : null,
    unread: varied && i % 3 == 0 ? 0 : null,
  ),
);

void main() {
  testWidgets('reader text size does not rebuild the scrolled shelf', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    final library = _ObservedShelf.large();
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    final settings = tester
        .widget<LibraryShelf>(find.byType(LibraryShelf))
        .settings;
    final viewport = find.byType(BookViewport);
    await tester.drag(viewport, const Offset(0, -420));
    await tester.pumpAndSettle();
    final before = tester.widget<BookViewport>(viewport);
    final tile = tester.widget<ShelfTile>(find.byType(ShelfTile).first);
    await settings.update(size: settings.size + 1);
    await tester.pumpAndSettle();
    expect(tester.widget<BookViewport>(viewport), same(before));
    expect(tester.widget<ShelfTile>(find.byType(ShelfTile).first), same(tile));
    await settings.update(columns: 3);
    await tester.pumpAndSettle();
    expect(tester.widget<BookViewport>(viewport).columns, 3);
    expect(library.queries, 1);
  });

  testWidgets('private scrolling leaves the regular shelf position intact', (
    tester,
  ) async {
    await tester.pumpWidget(Omnira(library: _ObservedShelf.large()));
    await tester.pumpAndSettle();
    final settings = tester
        .widget<LibraryShelf>(find.byType(LibraryShelf))
        .settings;
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(BookViewport),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position().jumpTo(1600);
    await tester.pumpAndSettle();
    await settings.update(incognito: true);
    await tester.pumpAndSettle();
    expect(position().pixels, 0);
    position().jumpTo(2300);
    await tester.pumpAndSettle();
    await settings.update(incognito: false);
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(1600, 1));
  });

  testWidgets('launching Library does not load all book summaries', (
    tester,
  ) async {
    final library = _ObservedShelf();
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    expect(find.text('An Atlas of Rain'), findsOneWidget);
    expect(library.fullReads, 0);
  });
  testWidgets('a newly chosen category can retry before its tab exists', (
    tester,
  ) async {
    final library = _ObservedShelf();
    final services = AppServices.create(
      categoryRules: CategoryRulesFixture(library),
    );
    addTearDown(services.dispose);
    await tester.pumpWidget(Omnira(library: library, services: services));
    await tester.pumpAndSettle();
    library.rejectCategory = await library.createCollection(
      'Weekend',
      bookId: 1,
    );
    await tester.tap(find.byTooltip('Categories').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weekend'));
    await tester.pumpAndSettle();
    expect(find.textContaining('internal'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('An Atlas of Rain'), findsOneWidget);
    expect(find.text('Wild Orchard'), findsNothing);
    expect(library.queries, 3);
  });

  testWidgets('a keyboard tab change ends selection and restores navigation', (
    tester,
  ) async {
    await tester.pumpWidget(Omnira(library: _ObservedShelf()));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('An Atlas of Rain'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderNavigation), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderNavigation>(find.byType(ReaderNavigation)).selected,
      ReaderTab.updates,
    );
  });

  testWidgets('out-of-range book links cannot wrap to a different native id', (
    tester,
  ) async {
    final library = _ObservedShelf();
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(ReaderNavigation)).l10n;
    for (final url in [
      'omnira://book/4294967297',
      'https://reader.invalid/?book=4294967297',
    ]) {
      deepLinkChannel.dispatchRaw(url);
      await tester.pumpAndSettle();
      expect(library.pages, isEmpty);
      expect(find.text(s.shelfBookMissing(4294967297)), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text(s.shelfBookMissing(4294967297)), findsNothing);
    }
  });

  testWidgets('editing membership issues a single fresh shelf query', (
    tester,
  ) async {
    final library = _ObservedShelf();
    await library.createCollection('Weekend');
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('An Atlas of Rain'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Change category'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Weekend'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(library.queries, 2);
    expect(find.byType(ReaderNavigation), findsOneWidget);
  });
  testWidgets(
    'bulk selection spans unmounted pages without reading all summaries',
    (tester) async {
      final library = _ObservedShelf.large();
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      expect(library.fullReads, 0);
      expect(library.pages, isEmpty);
      await tester.longPress(find.text('Book 00000'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Select All'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Mark as read'));
      await tester.pumpAndSettle();
      expect(library.selected, List.generate(10000, (i) => i + 1));
      expect(library.queries, 2);
      expect(library.fullReads, 0);
      expect(library.pages, isEmpty);
    },
  );

  testWidgets(
    'large shelf restores each category sort and filter across tabs and restart',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final preferences = await SharedPreferences.getInstance();
      final library = _ObservedShelf.large(varied: true);
      final coast = await library.createCollection('Coast');
      final hills = await library.createCollection('Hills');
      for (var i = 0; i < 600; i++) {
        await library.assign(i < 300 ? coast : hills, i + 1, true);
      }

      Future<void> mount() async {
        await tester.pumpWidget(
          Omnira(library: library, preferences: preferences),
        );
        await tester.pumpAndSettle();
      }

      final viewport = find.byType(BookViewport);
      void expectShelf(int count, List<int> first) {
        expect(tester.widget<BookViewport>(viewport).itemCount, count);
        final tiles = tester.widgetList<ShelfTile>(find.byType(ShelfTile));
        expect(tiles.take(first.length).map((tile) => tile.book.id), first);
      }

      Future<void> tap(String label) => tapVisible(tester, find.text(label));
      await mount();
      final s = tester.element(viewport).l10n;
      expectShelf(10000, [1, 2]);
      await tap('Coast');
      await tapVisible(tester, find.byTooltip(s.filter));
      await tap(s.bookFlowPerCategory);
      await tap(s.downloaded);
      await tap(s.sort);
      await tap(s.title);
      await tap(s.apply);
      expectShelf(150, [299, 297]);

      await tap('Hills');
      expectShelf(300, [301, 302]);
      await tapVisible(tester, find.byTooltip(s.filter));
      await tap(s.unread);
      await tap(s.sort);
      final sortingList = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      await tester.scrollUntilVisible(
        find.text(s.totalChapters),
        120,
        scrollable: sortingList.last,
      );
      await tap(s.totalChapters);
      await tap(s.apply);
      expectShelf(200, [303, 305]);
      await tap('Coast');
      expectShelf(150, [299, 297]);

      await tester.pumpWidget(const SizedBox());
      await preferences.reload();
      await mount();
      expectShelf(150, [299, 297]);
      await tap('Hills');
      expectShelf(200, [303, 305]);
      expect(library.pages, isEmpty);
      final scroll = find.descendant(
        of: viewport,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scroll.first).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Book 00599'), findsOneWidget);
      expect(library.pages, isNotEmpty);
      expect(
        library.pages.every((page) => page.length <= ShelfPages.size),
        isTrue,
      );
      expect(library.fullReads, 0);
      expect(library.queries, 8);
    },
  );

  testWidgets(
    'each search starts at the top and closing restores the shelf offset',
    (tester) async {
      final library = _ObservedShelf.large();
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(BookViewport),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      position().jumpTo(1600);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search library'));
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      position().jumpTo(2300);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Book 01');
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(1600, 1));
    },
  );

  testWidgets('delayed global searches cannot replace a later result', (
    tester,
  ) async {
    final library = _ObservedShelf();
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search library'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'old');
    await tester.pump(const Duration(milliseconds: 450));
    expect(library.searches, ['old']);
    await tester.enterText(find.byType(TextField), 'Orchard');
    await tester.pump(const Duration(milliseconds: 450));
    // The shelf queues the latest query behind its single running search.
    expect(library.searches, ['old']);
    library.waiting.complete(await library.queryShelf(ShelfView()));
    await tester.pumpAndSettle();
    expect(library.searches, ['old', 'Orchard']);
    expect(find.text('An Atlas of Rain'), findsNothing);
    expect(find.text('Wild Orchard'), findsOneWidget);
  });

  testWidgets('retry after overlapping failures reads only the latest search', (
    tester,
  ) async {
    final library = _ObservedShelf();
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Search library'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'old');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.enterText(find.byType(TextField), 'Orchard');
    await tester.pump(const Duration(milliseconds: 450));
    expect(library.searches, ['old']);
    library.rejectCategory = 0;
    library.waiting.completeError(StateError('superseded search'));
    await tester.pumpAndSettle();
    expect(find.text('An Atlas of Rain'), findsNothing);
    expect(find.textContaining('superseded search'), findsNothing);
    expect(find.textContaining('internal'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(library.searches, ['old', 'Orchard']);
    expect(find.text('Wild Orchard'), findsOneWidget);
    expect(find.text('An Atlas of Rain'), findsNothing);
    expect(library.fullReads, 0);
  });

  testWidgets(
    'a page result fills waiting slots without rebuilding visible books',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = _ObservedShelf.large();
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(BookViewport),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      Finder row(int id) =>
          find.byWidgetPredicate((w) => w is ShelfTile && w.book.id == id);
      final viewport = find.byType(BookViewport);
      final columns = Space.gridColumns(
        tester.getSize(viewport).width,
        tester.widget<BookViewport>(viewport).columns,
      );
      final stride =
          tester.getTopLeft(row(columns + 1)).dy - tester.getTopLeft(row(1)).dy;
      expect(stride, greaterThan(0));
      for (final page in [1, 2]) {
        final hold = Completer<void>();
        library.holdPage = hold;
        final end = page * ShelfPages.size;
        position.jumpTo(((end - 2) ~/ columns) * stride);
        await tester.pump();
        await tester.pump();
        expect(library.pages, hasLength(page));
        expect(row(end + 1), findsNothing);
        final visible = tester.widget<ShelfTile>(row(end - 1));
        hold.complete();
        await tester.pumpAndSettle();
        expect(row(end + 1), findsOneWidget);
        expect(tester.widget<ShelfTile>(row(end - 1)), same(visible));
      }
      final loaded = row(2 * ShelfPages.size + 1);
      await tester.longPress(loaded);
      await tester.pumpAndSettle();
      expect(tester.widget<ShelfTile>(loaded).selected, isTrue);
      expect(library.pages, hasLength(2));
      expect(library.queries, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a stale page reloads the snapshot and does not paint an old item',
    (tester) async {
      final library = _ObservedShelf.large()..staleReads = 1;
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byType(BookViewport),
        matching: find.byType(Scrollable),
      );
      final state = tester.state<ScrollableState>(scrollable.first);
      state.position.jumpTo(5200);
      await tester.pumpAndSettle();
      expect(library.pages, isNotEmpty);
      expect(library.queries, 2);
      expect(library.pages.every((page) => page.length <= 64), isTrue);
      expect(find.byType(ShelfTile), findsWidgets);
      expect(library.fullReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a failed later page retries without dropping the shelf', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = _ObservedShelf.large()..failedReads = 1;
    await tester.pumpWidget(Omnira(library: library));
    await tester.pumpAndSettle();
    final viewport = find.byType(BookViewport);
    final scroll = find.descendant(
      of: viewport,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scroll.first).position;
    Finder row(int id) =>
        find.byWidgetPredicate((w) => w is ShelfTile && w.book.id == id);
    final columns = Space.gridColumns(
      tester.getSize(viewport).width,
      tester.widget<BookViewport>(viewport).columns,
    );
    final stride =
        tester.getTopLeft(row(columns + 1)).dy - tester.getTopLeft(row(1)).dy;
    final offset = ((ShelfPages.size - 2) ~/ columns) * stride;
    position.jumpTo(offset);
    await tester.pumpAndSettle();
    expect(row(63), findsOneWidget);
    expect(row(65), findsNothing);
    expect(find.textContaining('private page error'), findsNothing);
    expect(library.pages, hasLength(1));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(row(65), findsOneWidget);
    expect(position.pixels, closeTo(offset, 1));
    expect(library.queries, 1);
    expect(library.pages, hasLength(2));
    expect(library.pages.last, library.pages.first);
    expect(library.fullReads, 0);
  });

  test(
    'retired shelves share two page reads and wake only the latest',
    () async {
      final library = _ObservedShelf.large();
      final result = await library.queryShelf(ShelfView());
      final reads = ShelfPageReads();
      final gate = Completer<void>();
      final calls = <int>[];
      ShelfPages? window;
      for (var i = 0; i < 6; i++) {
        window?.dispose();
        window = ShelfPages(
          result,
          reads: reads,
          load: (ids) async {
            calls.add(i);
            await gate.future;
            if (i == 0) throw const StaleShelf();
            return library.shelfPage(ids);
          },
          failed: (_) => fail('Retired page reached the current shelf'),
        );
        window.at(64);
        window.at(128);
        await Future<void>.delayed(Duration.zero);
      }
      expect(calls, [0, 0]);
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(calls, [0, 0, 5, 5]);
      expect(window!.at(128)?.id, result.ids[128]);
      window.dispose();
    },
  );

  test('a fling keeps only a bounded number of pending pages', () async {
    final library = _ObservedShelf.large();
    final result = await library.queryShelf(ShelfView());
    final requests = <Completer<List<Book>>>[];
    final window = ShelfPages(
      result,
      load: (ids) {
        requests.add(Completer<List<Book>>());
        return requests.last.future;
      },
      changed: () {},
      failed: (_) => fail('unexpected callback'),
    );
    for (var i = 64; i < 10000; i += 64) {
      window.at(i);
    }
    await Future<void>.delayed(Duration.zero);
    expect(requests.length, inInclusiveRange(1, 2));
    window.dispose();
    for (final page in requests) {
      page.complete([]);
    }
    await Future<void>.delayed(Duration.zero);
    expect(requests.length, lessThanOrEqualTo(2));
  });
}
