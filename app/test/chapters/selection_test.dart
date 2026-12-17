import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

void main() {
  testWidgets(
    'long press starts selection, select-between and batch mark through the highest ordinal',
    (tester) async {
      final library = ChapterLibrary();
      final book = await library.saveBook('Synthetic', 'Author', [
        for (final title in ['One', 'Two', 'Three', 'Four'])
          (title: title, text: 'Text'),
      ]);
      await openBook(tester, library, book);
      await press(tester, find.text('Two'), hold: true);
      expect(library.edits, isEmpty);
      await press(tester, find.text('Four'));
      await press(tester, find.byTooltip('Select Between'));
      await press(tester, find.byTooltip('Bookmark'));
      expect(library.edits.single.bookmarked, isTrue);
      expect(library.edits.single.indices, [1, 2, 3]);
      await press(tester, find.text('Three'), hold: true);
      await press(tester, find.byTooltip('Mark Previous as read'));
      expect(library.edits.last.read, isTrue);
      expect(library.edits.last.indices, [0, 1, 2]);
      expect(find.byTooltip('Select All'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
