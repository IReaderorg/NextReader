import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_mutations.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../chapters/fixtures.dart' as detail;
import 'shelf_workflow_test.dart' show BulkLibrary, mount, press;

mixin _Organization implements BookOrganizer {
  int lookups = 0;
  bool failRead = false;
  final archivedIds = <int>{};
  final pinnedIds = <int>{};

  @override
  Future<({bool archived, bool pinned})> bookOrganization(int bookId) async {
    lookups++;
    if (failRead) throw StateError('unavailable');
    return (
      archived: archivedIds.contains(bookId),
      pinned: pinnedIds.contains(bookId),
    );
  }

  @override
  Future<void> organizeBooks(
    List<int> bookIds, {
    bool? archived,
    bool? pinned,
  }) async {
    if (archived == true) archivedIds.addAll(bookIds);
    if (archived == false) archivedIds.removeAll(bookIds);
    if (pinned == true) pinnedIds.addAll(bookIds);
    if (pinned == false) pinnedIds.removeAll(bookIds);
  }
}

class _DetailLibrary extends detail.ChapterLibrary with _Organization {}

class _Shelf extends BulkLibrary with _Organization {
  late ShelfView requested;
  String? requestedSearch;

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    requested = view;
    requestedSearch = search;
    final page = await super.queryShelf(ShelfView(), limit: limit);
    final archived = view.filters[ShelfRule.archived] == true;
    final visible = page.items
        .where((book) => archivedIds.contains(book.id) == archived)
        .toList();
    return ShelfSnapshot(
      category: view.category,
      libraryCount: page.libraryCount,
      tabs: const [],
      ids: [for (final book in visible) book.id],
      items: visible,
    );
  }
}

void main() {
  testWidgets(
    'a fully archived shelf remains reachable without changing saved filters',
    (tester) async {
      final library = _Shelf();
      final initial = await library.queryShelf(ShelfView());
      library.archivedIds.addAll(initial.ids);
      final saved = ShelfView(
        order: ShelfOrder.lastUpdated,
        ascending: false,
        category: 41,
        filters: const {ShelfRule.unread: true, ShelfRule.pinned: false},
        overrides: const {ShelfDisplay.hideCategorized},
      ).encode();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.update(shelfView: saved);
      await mount(tester, library, settings: settings);
      final s = tester.element(find.byType(LibraryShelf)).l10n;
      expect(find.byType(ShelfTile), findsNothing);
      await press(tester, find.byTooltip(s.moreOptions));
      await press(tester, find.text(s.organizeArchive).last);
      expect(library.requested.category, 0);
      expect(library.requested.filters, {ShelfRule.archived: true});
      expect(library.requestedSearch, '');
      expect(settings.shelfView, saved);
      expect(find.byType(ShelfTile), findsWidgets);

      await tester.longPress(find.byType(ShelfTile).first);
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip(s.organizeUnarchive));
      expect(library.archivedIds, hasLength(initial.ids.length - 1));
      expect(library.lookups, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(library.requested.encode(), saved);
      expect(library.requestedSearch, isNull);
      expect(settings.shelfView, saved);
      expect(library.lookups, 0);
    },
  );

  testWidgets(
    'bulk pin uses selected IDs without looking up individual books',
    (tester) async {
      final library = _Shelf();
      await mount(tester, library);
      final s = tester.element(find.byType(LibraryShelf)).l10n;
      final tiles = find.byType(ShelfTile);
      final ids = tester
          .widgetList<ShelfTile>(tiles)
          .take(2)
          .map((t) => t.book.id)
          .toSet();
      expect(ids, hasLength(2));
      await tester.longPress(tiles.first);
      await tester.pumpAndSettle();
      await press(tester, tiles.at(1));
      await press(tester, find.byTooltip(s.organizePin));
      expect(library.pinnedIds, ids);
      expect(library.archivedIds, isEmpty);
      expect(library.lookups, 0);
    },
  );

  testWidgets(
    'detail menu reads once per opening and reflects each independent edit',
    (tester) async {
      final library = _DetailLibrary();
      final book = await library.saveBook('Map', 'Writer', [
        (title: 'Section one', text: 'First line'),
      ]);
      await detail.openBook(tester, library, book);
      final s = tester.element(find.byType(BookPage)).l10n;
      Future<void> menu() =>
          detail.press(tester, find.byTooltip(s.bookActions));
      expect(library.lookups, 0);
      await menu();
      expect(library.lookups, 1);
      expect(find.text(s.organizeArchive), findsOneWidget);
      await detail.press(tester, find.text(s.organizePin));
      expect(library.pinnedIds, {book.id});
      await menu();
      expect(library.lookups, 2);
      expect(find.text(s.organizeUnpin), findsOneWidget);
      await detail.press(tester, find.text(s.organizeArchive));
      expect(library.archivedIds, {book.id});
      expect(library.pinnedIds, {book.id});
      await menu();
      expect(library.lookups, 3);
      await detail.press(tester, find.text(s.organizeUnarchive));
      expect(library.archivedIds, isEmpty);
      expect(library.pinnedIds, {book.id});

      library.failRead = true;
      await menu();
      expect(find.text(s.shelfLoadFailed), findsOneWidget);
      expect(find.text(s.organizePin), findsNothing);
      expect(find.text(s.organizeArchive), findsNothing);
      expect(find.text(s.exportEpub), findsOneWidget);
    },
  );
}
