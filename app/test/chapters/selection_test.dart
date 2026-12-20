import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'fixtures.dart';

void main() {
  testWidgets(
    'Arabic selection removes only the chosen bookmark with the reader action',
    (tester) async {
      final library = ChapterLibrary();
      final book = await library.saveBook('Sea', 'A', [
        (title: 'Noon', text: 'Day'),
        (title: 'Dawn', text: 'Morning'),
      ]);
      await library.bookmark(book.id, 0, true);
      await library.bookmark(book.id, 1, true);
      await openBook(
        tester,
        library,
        book,
        locale: const Locale('ar'),
        rtl: true,
      );
      await press(tester, find.text('Dawn'), hold: true);
      final labels = tester.element(find.byType(ChapterActionBar)).l10n;
      final remove = find.byTooltip(labels.readerRemoveBookmark);
      expect(remove, findsOneWidget);
      expect(
        tester.getSemantics(remove),
        isSemantics(isButton: true, hasTapAction: true),
      );
      await press(tester, remove);
      expect(library.edits.single.indices, [1]);
      expect(library.edits.single.bookmarked, isFalse);
      expect((await library.contents(book.id)).map((c) => c.bookmarked), [
        true,
        false,
      ]);
    },
  );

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
