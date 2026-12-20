import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';

void main() {
  testWidgets(
    'page layout keeps the chapter direction and the interface swipe',
    (tester) async {
      final text = 'The first line.\n${'از کنار رودخانه.\n' * 120}';
      final progress = <PageProgress>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: PagedChapter(
                content: ChapterBody(text: text),
                initialFraction: 0,
                transitions: false,
                onProgress: progress.add,
                onBoundary: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      EditableTextState field() =>
          tester.state<EditableTextState>(find.byType(EditableText));
      expect(field().renderEditable.textDirection, TextDirection.ltr);
      expect(field().textEditingValue.text, startsWith('The first line.'));
      expect(
        Directionality.of(tester.element(find.byType(PageView))),
        TextDirection.rtl,
      );
      await tester.fling(find.byType(PageView), const Offset(640, 0), 800);
      await tester.pumpAndSettle();
      expect(progress.last.page, 1);
      expect(field().textEditingValue.text, startsWith('از کنار رودخانه'));
      expect(field().renderEditable.textDirection, TextDirection.ltr);
    },
  );

  testWidgets(
    'paging keeps focused text and chapter UTF-16 offsets across a swipe and reflow',
    (tester) async {
      final key = GlobalKey<PagedChapterState>();
      final text =
          '${'first paragraph at sunrise with a long title\n' * 60}TARGET HERE\n${'more\n' * 120}';
      final offset = text.indexOf('TARGET');
      final progress = <PageProgress>[];
      final actions = <ReadingAction>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PagedChapter(
              key: key,
              content: ChapterBody(
                text: text,
                focus: TextRange(start: offset, end: offset + 6),
              ),
              initialFraction: 0,
              transitions: false,
              onProgress: progress.add,
              onBoundary: actions.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(progress.last.page, greaterThan(0));
      expect(progress.last.count, greaterThan(progress.last.page + 1));
      final before = progress.last;
      expect(find.textContaining('TARGET HERE'), findsOneWidget);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final size in [const Size(360, 440), const Size(800, 600)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(find.textContaining('TARGET HERE'), findsOneWidget);
      }
      expect(progress.last.page, before.page);
      await tester.fling(find.byType(PageView), const Offset(-640, 0), 800);
      await tester.pumpAndSettle();
      expect(progress.last.page, before.page + 1);
      await key.currentState!.step(false);
      await tester.pumpAndSettle();
      expect(progress.last.page, before.page);
      await tester.flingFrom(
        const Offset(779, 320),
        const Offset(-620, 0),
        1800,
      );
      await tester.pumpAndSettle();
      expect(progress.last.page, before.page + 1);
      await key.currentState!.step(false);
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(360, 660));
      await tester.pumpAndSettle();
      expect(progress.last.count, greaterThan(before.count));
      expect(progress.last.fraction, closeTo(before.fraction, .12));
      key.currentState!.seek(1);
      await tester.pumpAndSettle();
      await key.currentState!.step(true);
      expect(actions, [ReadingAction.forward]);
      expect(tester.takeException(), isNull);
    },
  );
}
