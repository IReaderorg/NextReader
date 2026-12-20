import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';

void shelfQueryTests() {
  group('Shelf snapshots', () {
    late NativeLibrary library;

    setUp(() async {
      final directory = await Directory.systemTemp.createTemp(
        'nextreader-shelf-',
      );
      addTearDown(() => directory.delete(recursive: true));
      library = NativeLibrary(database: '${directory.path}/library.sqlite3');
      addTearDown(library.releaseIdleConnections);
    });

    Future<int> add(String title, String author, int count) async =>
        (await library.saveBook(title, author, [
          for (var i = 0; i < count; i++)
            (title: 'Chapter $i', text: 'From $title, $i.'),
        ])).id;

    testWidgets(
      'resolves requested IDs in order and signals stale selections',
      (tester) async {
        expect(await library.randomBook(), isNull);
        final z = await add('Zenith', 'Ada', 1);
        expect((await library.randomBook())?.id, z);
        final a = await add('Atlas', 'Bela', 1);
        final c = await add('Cinder', 'Chie', 1);
        final first = await library.queryShelf(ShelfView(), limit: 1);
        expect(first.libraryCount, 3);
        expect(first.ids, [a, c, z]);
        expect(first.items.single.id, a);
        expect(first.items.single.hasCover, isFalse);
        expect(await library.cover(a), isNull);
        final b = await add('Blue', 'Reed', 1);
        final rest = await library.shelfPage(first.ids.sublist(1));
        expect(rest.map((book) => book.id), [c, z]);
        expect(rest.every((book) => !book.hasCover), isTrue);
        expect((await library.shelfPage([b, a])).map((book) => book.id), [
          b,
          a,
        ]);
        await library.remove(c);
        await expectLater(
          library.shelfPage([c, z]),
          throwsA(isA<StaleShelf>()),
        );
        await expectLater(
          library.reviewShelfFiling([z, c]),
          throwsA(isA<StaleShelf>()),
        );
        expect((await library.queryShelf(ShelfView())).ids, [a, b, z]);
        await expectLater(
          library.queryShelf(ShelfView(), limit: 129),
          throwsA(anything),
        );
      },
    );

    testWidgets('retains every sort and filter through the native bridge', (
      tester,
    ) async {
      final z = await add('Zenith', 'Ada', 3);
      final a = await add('Atlas', 'Enzo', 1);
      final c = await add('Cinder', 'Chie', 2);
      await library.position(z, 0, .5);
      await library.markRead(z, 0, true);
      await library.markRead(a, 0, true);
      await library.favorite(c, true);

      for (final (order, ascending, descending) in [
        (ShelfOrder.title, [a, c, z], [z, c, a]),
        (ShelfOrder.lastRead, [a, c, z], [z, a, c]),
        (ShelfOrder.dateAdded, [z, a, c], [c, a, z]),
        (ShelfOrder.unread, [a, z, c], [z, c, a]),
        (ShelfOrder.total, [a, c, z], [z, c, a]),
        (ShelfOrder.author, [z, c, a], [a, c, z]),
        (ShelfOrder.progress, [a, c, z], [z, a, c]),
      ]) {
        final view = ShelfView(order: order);
        final up = await library.queryShelf(view, limit: 1);
        expect(up.ids, ascending, reason: 'Ascending $order');
        expect(up.items.single.id, ascending.first);
        expect(up.resume?.id, z);
        final down = await library.queryShelf(view.sortBy(order));
        expect(down.ids, descending, reason: 'Descending $order');
      }

      for (final (filter, matching) in [
        (ShelfRule.unread, [c, z]),
        (ShelfRule.finished, [a]),
        (ShelfRule.downloaded, [a, c, z]),
        (ShelfRule.inProgress, [z]),
        (ShelfRule.favorites, [c]),
        (ShelfRule.started, [z]),
      ]) {
        final include = ShelfView().toggle(filter);
        expect(
          (await library.queryShelf(include)).ids,
          matching,
          reason: 'Include $filter',
        );
        expect(
          (await library.queryShelf(include.toggle(filter))).ids,
          [a, c, z].where((id) => !matching.contains(id)).toList(),
          reason: 'Exclude $filter',
        );
      }
      final combined = ShelfView(
        filters: const {ShelfRule.unread: true, ShelfRule.favorites: false},
      );
      expect((await library.queryShelf(combined)).ids, [z]);
    });

    testWidgets('a second client cannot change reviewed filing or removal', (
      tester,
    ) async {
      final a = await add('North', 'Reader', 1);
      final b = await add('South', 'Reader', 1);
      final before = await library.createCollection('Before', bookId: a);
      final after = await library.createCollection('After');
      final ids = [a, b];
      final editing = await library.reviewShelfFiling(ids);
      final clearing = await library.reviewShelfFiling(ids, unfile: true);
      await library.assign(before, a, false);
      await library.assign(before, b, true);
      await expectLater(
        library.changeShelfCategories(
          ids,
          [after],
          [],
          revision: editing.revision,
        ),
        throwsA(isA<StaleShelf>()),
      );
      await expectLater(
        library.unfileShelf(ids, revision: clearing.revision),
        throwsA(isA<StaleShelf>()),
      );
      expect(await library.members(before), {b});
      expect(await library.members(after), isEmpty);
      final retry = await library.reviewShelfFiling([b]);
      await library.changeShelfCategories(
        [b],
        [after],
        [],
        revision: retry.revision,
      );
      expect(await library.members(after), {b});
      final remove = await library.reviewShelfFiling([b], unfile: true);
      await library.unfileShelf([b], revision: remove.revision);
      expect(await library.members(after), isEmpty);
      expect(await library.members(before), isEmpty);
      expect((await library.contents(b)).single.title, 'Chapter 0');
    });

    testWidgets(
      'search ignores the chosen tab, category actions include off-page books',
      (tester) async {
        final a = await add('Atlas', 'SÉA', 1);
        final b = await add('Blue', 'Ada', 1);
        final c = await add('Cinder', 'Enzo', 1);
        final group = await library.createCollection('Travel', bookId: a);
        await library.assign(group, b, true);
        final other = await library.createCollection('Other', bookId: c);
        final both = await library.createCollection('Both', bookId: a);
        await library.assign(both, b, true);
        await library.assign(both, c, true);
        final view = ShelfView(category: group)
            .toggleDisplay(ShelfDisplay.hideCategorized);
        final first = await library.queryShelf(view, limit: 1);
        expect(first.tabs.first.count, 0);
        expect(first.ids, [a, b]);
        expect(first.items.single.id, a);
        final selected = (await library.reviewShelfFiling(first.ids))
            .memberships;
        expect(
          {for (final row in selected.entries) row.key.id: row.value},
          {group: 2, other: 0, both: 2},
        );

        final search = await library.queryShelf(view, search: '');
        expect(search.tabs, isEmpty);
        expect(search.category, 0);
        expect(search.resume, isNull);
        expect(search.ids, [a, b, c]);
        expect((await library.queryShelf(view, search: ' séA ')).ids, [a]);
        final smart = view
            .toggleDisplay(ShelfDisplay.smartCategories)
            .toggleDisplay(ShelfDisplay.all);
        final fallback = await library.queryShelf(smart.inCategory(0xffffffff));
        expect(fallback.category, SmartCategory.inProgress.id);
        expect(fallback.tabs.first.name, isEmpty);
        expect(fallback.tabs.first.count, 0);
        final downloaded = await library.queryShelf(
          smart.inCategory(SmartCategory.downloaded.id),
        );
        expect(downloaded.ids, [a, b, c]);
        await library.deleteCollection(group);
        expect((await library.queryShelf(view)).category, 0);
        expect(
          (await library.queryShelf(smart)).category,
          SmartCategory.inProgress.id,
        );
      },
    );
  });
}
