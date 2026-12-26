import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;
import 'package:nextreader/app.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets('incognito reading leaves history and progress untouched', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = PreviewLibrary();
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Incognito mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('The Night Ferry'),
          matching: find.byType(ShelfTile),
        ),
        matching: find.byTooltip('Open last chapter'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ChapterBody),
        matching: find.textContaining('The last ferry', findRichText: true),
      ),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(await library.activity(history: true, offset: 0), isEmpty);
    expect((await library.books()).every((book) => !book.started), isTrue);
  });
  testWidgets(
    'open from Updates, continue from History and clear without deleting books',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final library = PreviewLibrary(empty: true);
      await library.importBook();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Updates').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chapter 2').first);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ChapterBody),
          matching: find.textContaining('By morning', findRichText: true),
        ),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('History').last);
      await tester.pumpAndSettle();
      expect(find.text('Chapter 2'), findsOneWidget);
      final labels = tester.element(find.byType(ActivityPage)).l10n;
      await tester.tap(find.byTooltip(labels.moreOptions));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.clear));
      await tester.pumpAndSettle();
      expect(find.text('No reading history'), findsOneWidget);
      expect((await library.books()).single.chapter, 1);
    },
  );

  test('PreviewLibrary filters Updates by category before paging and matches tie ordering', () async {
    final library = PreviewLibrary(empty: true);
    final older = await library.saveBook('Older', 'A', [
      (title: 'O1', text: 'text'),
      (title: 'O2', text: 'text'),
    ]);
    final uncat = await library.saveBook('Uncat', 'B', [
      (title: 'U1', text: 'text'),
    ]);
    final newer = await library.saveBook('Newer', 'C', [
      (title: 'N1', text: 'text'),
      (title: 'N2', text: 'text'),
    ]);
    final fantasy = await library.createCollection('Fantasy', bookId: older.id);
    await library.createCollection('Sci-Fi', bookId: newer.id);

    final filtered = await library.activity(
      history: false,
      offset: 0,
      limit: 2,
      filter: ActivityFilter.category(fantasy),
    );
    expect(filtered.map((e) => (e.bookId, e.index)), [
      (older.id, 1),
      (older.id, 0),
    ]);

    final uncategorized = await library.activity(
      history: false,
      offset: 0,
      limit: 10,
      filter: const ActivityFilter.uncategorized(),
    );
    expect(uncategorized.map((e) => e.bookId), [uncat.id]);
  });

  test('PreviewLibrary.clearUpdates hides prior books while keeping History and new books', () async {
    final library = PreviewLibrary(empty: true);
    final first = await library.importBook();
    await library.position(first.id, 0, 0.5);
    expect(await library.activity(history: false, offset: 0), isNotEmpty);

    await library.clearUpdates();
    expect(await library.activity(history: false, offset: 0), isEmpty);
    expect(await library.activity(history: true, offset: 0), hasLength(1));
    expect(await library.books(), hasLength(1));

    await Future<void>.delayed(const Duration(milliseconds: 10));
    final second = await library.saveBook('Later', 'Author', [
      (title: 'L1', text: 'new text'),
    ]);
    final recent = await library.activity(history: false, offset: 0);
    expect(recent.map((e) => e.bookId), [second.id]);
  });

  test('PreviewLibrary filters History by search, groupByNovel, date bounds and removes single entry', () async {
    final library = PreviewLibrary(empty: true);
    final alpha = await library.saveBook('Starlight Chronicle', 'A', [
      (title: 'Prologue', text: 'text'),
      (title: 'Lantern Hall', text: 'text'),
    ]);
    final beta = await library.saveBook('Harbor Tales', 'B', [
      (title: 'Arrival', text: 'text'),
      (title: 'Departure', text: 'text'),
    ]);
    await library.position(alpha.id, 0, 0.5);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await library.position(alpha.id, 1, 0.6);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await library.position(beta.id, 0, 0.4);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await library.position(beta.id, 1, 0.8);

    final grouped = await library.activity(
      history: true,
      offset: 0,
      limit: 10,
      filter: const ActivityFilter.history(groupByNovel: true),
    );
    expect(grouped.map((e) => (e.bookId, e.index)), [
      (beta.id, 1),
      (alpha.id, 1),
    ]);

    final searched = await library.activity(
      history: true,
      offset: 0,
      limit: 10,
      filter: const ActivityFilter.history(search: 'lantern'),
    );
    expect(searched.map((e) => (e.bookId, e.index)), [(alpha.id, 1)]);

    await library.removeHistoryEntry(beta.id, 1);
    final remaining = await library.activity(history: true, offset: 0);
    expect(remaining.map((e) => (e.bookId, e.index)), [
      (beta.id, 0),
      (alpha.id, 1),
      (alpha.id, 0),
    ]);
    expect(
      (await library.books()).firstWhere((b) => b.id == beta.id).chapter,
      1,
    );
  });
}
