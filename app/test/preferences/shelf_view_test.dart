import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('shelf preferences retain every option with a large category ID', () {
    final old = ShelfView.decode('v1/dateAdded/asc/~unread');
    expect(old.show(ShelfDisplay.local), isFalse);
    expect(old.show(ShelfDisplay.language), isFalse);
    expect(old.encode(), 'v1/dateAdded/asc/~unread');
    for (final order in ShelfOrder.values) {
      final full = ShelfView(
        category: 0xffffffff,
        ascending: false,
        order: order,
        filters: {for (final rule in ShelfRule.values) rule: false},
        overrides: ShelfDisplay.values.toSet(),
      ).encode();
      expect(full.length, lessThanOrEqualTo(256));
      expect(ShelfView.decode(full).encode(), full);
    }
  });

  test('preserves signed smart IDs and tri-state shelf preferences', () {
    const encoded =
        'v1/lastRead/desc/@-4/~all/~smartCategories/+finished/-favorites';
    final view = ShelfView.decode(encoded);
    expect(view.category, SmartCategory.finished.id);
    expect(view.filters, {
      ShelfRule.finished: true,
      ShelfRule.favorites: false,
    });
    expect(view.encode(), encoded);
    expect(ShelfView.decode('v1/lastRead/desc/@-7').category, 0);
    expect(ShelfView.decode('v1/title/asc/@4294967295').category, 0xffffffff);
  });

  test(
    'a shelf snapshot retains full selection when only one page is visible',
    () async {
      final library = PreviewLibrary.fromBooks([
        for (var id = 1; id <= 131; id++)
          Book(id: id, title: 'Travel', author: 'Ada', count: 1),
      ]);
      final page = await library.queryShelf(ShelfView());
      expect(page.libraryCount, 131);
      expect(page.items, hasLength(64));
      expect(page.ids, hasLength(131));
      expect(page.tabs.single.count, 131);
      expect((await library.shelfPage([131, 65])).map((b) => b.id), [131, 65]);
      await library.remove(131);
      await expectLater(
        library.shelfPage([131, 65]),
        throwsA(isA<StaleShelf>()),
      );
      await expectLater(
        library.reviewShelfFiling([131, 65]),
        throwsA(isA<StaleShelf>()),
      );
    },
  );

  test(
    'search even when empty ignores a hidden All tab and remembered category',
    () async {
      final library = PreviewLibrary();
      final group = await library.createCollection('Travel', bookId: 1);
      final selected = ShelfView(category: group)
          .toggleDisplay(ShelfDisplay.all);
      final shelf = await library.queryShelf(selected);
      expect(shelf.category, group);
      expect(shelf.ids, [1]);
      final search = await library.queryShelf(selected, search: '');
      expect(search.ids, hasLength(3));
      expect(search.tabs, isEmpty);
      expect(search.category, 0);
      expect(search.resume, isNull);
      expect((await library.queryShelf(selected, search: 'rowe')).ids, [2]);
    },
  );

  test(
    'shelf filters survive a restart without changing per-book chapter filters',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      expect(settings.shelfView, isEmpty);
      await settings.saveChapterView(5, 'chapters');
      await settings.update(shelfView: 'library');
      final restored = ReadingPreferences(store);
      expect(restored.shelfView, 'library');
      expect(restored.chapterView(5), 'chapters');
    },
  );
}
