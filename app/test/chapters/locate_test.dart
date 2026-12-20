import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/design/chapter_list.dart';

import 'fixtures.dart';

void main() {
  testWidgets(
    'a current ordinal missing from the loaded book is not a filtered chapter',
    (tester) async {
      final library = ChapterLibrary();
      final book = await library.saveBook('Synthetic', 'Author', [
        (title: 'Here', text: 'Keep'),
      ]);
      await openBook(
        tester,
        library,
        Book(
          id: book.id,
          title: book.title,
          author: book.author,
          count: 10,
          chapter: 9,
          lastRead: 1,
        ),
      );
      expect(find.text('Here'), findsOneWidget);
      expect(find.byTooltip('Find Current Chapter'), findsNothing);
    },
  );

  testWidgets(
    'find current chapter anchors distant variable-height rows and supports both scroll directions',
    (tester) async {
      final library = ChapterLibrary();
      final initial = await library.saveBook('Synthetic', 'Author', [
        for (var i = 1; i <= 240; i++)
          (
            title: i % 7 == 0
                ? 'Long chapter $i with a title wrapping over multiple lines'
                : 'Part $i',
            text: 'Keep',
          ),
      ]);
      await library.position(initial.id, 197, .5);
      await openBook(
        tester,
        library,
        (await library.books()).single,
        size: const Size(340, 720),
      );
      expect(find.byType(ChapterList), findsOneWidget);
      expect(find.text('Part 198'), findsNothing);
      await press(tester, find.byTooltip('Find Current Chapter'));
      expect(find.text('Part 198').hitTestable(), findsOneWidget);
      expect(find.byType(ChapterRow).evaluate().length, lessThan(32));
      await tester.drag(find.byType(ChapterList), const Offset(0, 330));
      await tester.pumpAndSettle();
      expect(find.text('Part 195').hitTestable(), findsOneWidget);
      await tester.drag(find.byType(ChapterList), const Offset(0, -620));
      await tester.pumpAndSettle();
      expect(find.text('Part 200').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
