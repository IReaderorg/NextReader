import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_view.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'retains per-book display, sort and three-state filters across a restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final preferences = ReadingPreferences(store);
      final view =
          const ChapterView(
                order: ChapterOrder.title,
                descending: true,
                numbersOnly: true,
              )
              .toggle(ChapterFilter.unread)
              .toggle(ChapterFilter.locked)
              .toggle(ChapterFilter.locked);
      await preferences.saveChapterView(15, view.encode());
      final reopened = ReadingPreferences(store);
      expect(reopened.chapterView(16), isNull);
      final loaded = ChapterView.restore(reopened.chapterView(15));
      expect(loaded.order, ChapterOrder.title);
      expect(loaded.descending, isTrue);
      expect(loaded.numbersOnly, isTrue);
      expect(loaded.filters, {
        ChapterFilter.unread: true,
        ChapterFilter.locked: false,
      });
    },
  );

  test('malformed or missing settings restore the unfiltered source order', () {
    for (final input in [
      null,
      '',
      '{',
      '{"order":"unknown"}',
      '[]',
      '9' * 5000,
    ]) {
      final view = ChapterView.restore(input);
      expect(view.filters, isEmpty);
      expect(view.order, ChapterOrder.source);
      expect(view.descending, isFalse);
      expect(view.numbersOnly, isFalse);
    }
  });
}
