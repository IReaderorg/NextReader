import 'package:flutter_test/flutter_test.dart';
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
    () {
      final base = ShelfView();
      expect(base.select(books).map((b) => b.id), [1, 2, 3]);
      expect(base.sortBy(ShelfOrder.dateAdded).select(books).map((b) => b.id), [
        1,
        2,
        3,
      ]);
      expect(
        base
            .sortBy(ShelfOrder.dateAdded)
            .sortBy(ShelfOrder.dateAdded)
            .select(books)
            .map((b) => b.id),
        [3, 2, 1],
      );
      final included = base.toggle(ShelfRule.unread);
      expect(included.select(books).map((b) => b.id), [1, 2]);
      final downloaded = included.toggle(ShelfRule.downloaded);
      expect(downloaded.select(books).single.id, 2);
      final local = downloaded.toggle(ShelfRule.downloaded);
      expect(local.select(books, query: ' reader ').single.id, 1);
      expect(local.toggle(ShelfRule.downloaded).filters, included.filters);
      expect(included.toggle(ShelfRule.unread).select(books).single.id, 3);
      expect(base.toggle(ShelfRule.inProgress).select(books).single.id, 2);
      expect(base.toggle(ShelfRule.finished).select(books).single.id, 3);
    },
  );

  test('sort direction and filters survive a round trip', () {
    final view = ShelfView()
        .toggle(ShelfRule.downloaded)
        .toggle(ShelfRule.downloaded)
        .sortBy(ShelfOrder.total)
        .sortBy(ShelfOrder.total);
    final loaded = ShelfView.decode(view.encode());
    expect(loaded.ascending, isFalse);
    expect(loaded.filters, {ShelfRule.downloaded: false});
    expect(loaded.select(books).map((b) => b.id), [1, 3]);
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
    () {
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

      final startedOnly = ShelfView().toggle(ShelfRule.started);
      expect(startedOnly.select(sample).map((b) => b.id), [3, 2]);
      final unstartedOnly = startedOnly.toggle(ShelfRule.started);
      expect(unstartedOnly.select(sample).map((b) => b.id), [1]);

      final smartView = ShelfView()
          .toggleDisplay(ShelfDisplay.smartCategories)
          .inCategory(SmartCategory.downloaded.id);
      final restored = ShelfView.decode(smartView.encode());
      expect(restored.show(ShelfDisplay.smartCategories), isTrue);
      expect(restored.category, SmartCategory.downloaded.id);
      // Unknown negative smart category IDs reset safely.
      expect(ShelfView.decode('v1/title/asc/@-99').category, 0);

      expect(
        sample
            .where((b) => SmartCategory.inProgress.matches(b))
            .map((b) => b.id),
        [2],
      );
      expect(
        sample
            .where((b) => SmartCategory.downloaded.matches(b))
            .map((b) => b.id),
        [1, 3],
      );
      expect(
        sample
            .where((b) => SmartCategory.favorites.matches(b))
            .map((b) => b.id),
        [2],
      );
      expect(
        sample
            .where(
              (b) => SmartCategory.uncategorized.matches(
                b,
                categorizedIds: const {1, 3},
              ),
            )
            .map((b) => b.id),
        [2],
      );
    },
  );
}
