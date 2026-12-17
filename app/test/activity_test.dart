import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets('incognito reading leaves history and progress untouched', (
    tester,
  ) async {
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
    expect(find.textContaining('The last ferry'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(await library.activity(history: true, offset: 0), isEmpty);
    expect((await library.books()).every((book) => !book.started), isTrue);
  });
  testWidgets(
    'open from Updates, continue from History and clear without deleting books',
    (tester) async {
      final library = PreviewLibrary(empty: true);
      await library.importBook();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Updates').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chapter 2').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('By morning'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('History').last);
      await tester.pumpAndSettle();
      expect(find.text('Chapter 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('clear'));
      await tester.pumpAndSettle();
      expect(find.text('No reading history'), findsOneWidget);
      expect((await library.books()).single.chapter, 1);
    },
  );
}
