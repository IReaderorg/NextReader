import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_selection.dart';

const books = [
  Book(
    id: 2,
    title: 'Beta',
    author: 'Reader',
    count: 3,
    unread: 2,
    downloaded: 1,
  ),
  Book(
    id: 3,
    title: 'gamma',
    author: 'Other',
    count: 1,
    unread: 0,
    downloaded: 0,
    favorite: true,
  ),
  Book(
    id: 1,
    title: 'Alpha',
    author: 'Reader',
    count: 4,
    unread: 4,
    downloaded: 0,
  ),
];

void main() {
  test(
    'cycle include, exclude, off for filters applied together with book search',
    () async {
      final base = ShelfView();
      final library = PreviewLibrary.fromBooks(books);
      Future<List<int>> ids(ShelfView view, {String? search}) async =>
          (await library.queryShelf(view, search: search)).ids;
      expect(await ids(base), [1, 2, 3]);
      final byDate = base.sortBy(ShelfOrder.dateAdded);
      expect(await ids(byDate), [1, 2, 3]);
      expect(await ids(byDate.sortBy(ShelfOrder.dateAdded)), [3, 2, 1]);
      final included = base.toggle(ShelfRule.unread);
      expect(await ids(included), [1, 2]);
      final downloaded = included.toggle(ShelfRule.downloaded);
      expect((await ids(downloaded)).single, 2);
      final local = downloaded.toggle(ShelfRule.downloaded);
      expect((await ids(local, search: ' reader ')).single, 1);
      expect(local.toggle(ShelfRule.downloaded).filters, included.filters);
      expect((await ids(included.toggle(ShelfRule.unread))).single, 3);
      expect((await ids(base.toggle(ShelfRule.inProgress))).single, 2);
      expect((await ids(base.toggle(ShelfRule.finished))).single, 3);
    },
  );

  test('sort direction and filters survive a round trip', () async {
    final view = ShelfView()
        .toggle(ShelfRule.downloaded)
        .toggle(ShelfRule.downloaded)
        .sortBy(ShelfOrder.total)
        .sortBy(ShelfOrder.total);
    final loaded = ShelfView.decode(view.encode());
    expect(loaded.ascending, isFalse);
    expect(loaded.filters, {ShelfRule.downloaded: false});
    expect((await PreviewLibrary.fromBooks(books).queryShelf(loaded)).ids, [
      1,
      3,
    ]);
    for (final raw in ['', 'x', '[]', '{"version":1,"sort":"injected"}']) {
      expect(ShelfView.decode(raw).order, ShelfOrder.title);
    }
  });

  test(
    'display overrides and last category survive sorting and filter edits',
    () {
      final first = ShelfView()
          .toggleDisplay(ShelfDisplay.counts)
          .inCategory(42);
      final second = first
          .toggle(ShelfRule.favorites)
          .sortBy(ShelfOrder.dateAdded);
      final loaded = ShelfView.decode(second.encode());
      expect(loaded.category, 42);
      expect(loaded.show(ShelfDisplay.counts), isFalse);
      expect(loaded.show(ShelfDisplay.resume), isFalse);
      expect(loaded.show(ShelfDisplay.shortcut), isTrue);
      expect(loaded.show(ShelfDisplay.tabs), isTrue);
      expect(
        loaded.toggleDisplay(ShelfDisplay.counts).show(ShelfDisplay.counts),
        isTrue,
      );
    },
  );

  test(
    'selection follows visible IDs and invert cannot retain a hidden book',
    () {
      final selection = ShelfSelection();
      selection.toggle(2);
      selection.toggle(3);
      selection.invert([1, 2]);
      expect(selection.ids, {1});
      selection.all([1, 2, 2, 3]);
      expect(selection.ids, {1, 2, 3});
      selection.toggle(2);
      selection.between([1, 2, 3]);
      expect(selection.ids, {1, 2, 3});
      selection.restrict([2]);
      expect(selection.ids, {2});
      selection.clear();
      expect(selection.ids, isEmpty);
    },
  );

  test(
    'started filter and automatic smart categories round-trip and match books',
    () async {
      const sample = [
        Book(
          id: 1,
          title: 'Unstarted',
          author: 'A',
          count: 4,
          unread: 4,
          downloaded: 2,
          lastRead: 0,
        ),
        Book(
          id: 2,
          title: 'Reading',
          author: 'B',
          count: 4,
          unread: 2,
          downloaded: 0,
          lastRead: 1700,
          favorite: true,
        ),
        Book(
          id: 3,
          title: 'Done',
          author: 'C',
          count: 2,
          unread: 0,
          downloaded: 2,
          lastRead: 1800,
        ),
      ];

      final library = PreviewLibrary.fromBooks(sample);
      final startedOnly = ShelfView().toggle(ShelfRule.started);
      expect((await library.queryShelf(startedOnly)).ids, [3, 2]);
      final unstartedOnly = startedOnly.toggle(ShelfRule.started);
      expect((await library.queryShelf(unstartedOnly)).ids, [1]);

      final smartView = ShelfView()
          .toggleDisplay(ShelfDisplay.smartCategories)
          .inCategory(SmartCategory.downloaded.id);
      final restored = ShelfView.decode(smartView.encode());
      expect(restored.show(ShelfDisplay.smartCategories), isTrue);
      expect(restored.category, SmartCategory.downloaded.id);
      // Unknown negative smart category IDs reset safely.
      expect(ShelfView.decode('v1/title/asc/@-99').category, 0);

      Future<List<int>> smart(SmartCategory group) async =>
          (await library.queryShelf(restored.inCategory(group.id))).ids;
      expect(await smart(SmartCategory.inProgress), [2]);
      expect(await smart(SmartCategory.downloaded), [3, 1]);
      expect(await smart(SmartCategory.favorites), [2]);
      final category = await library.createCollection('Coast', bookId: 1);
      await library.assign(category, 3, true);
      expect(await smart(SmartCategory.uncategorized), [2]);
    },
  );
}
