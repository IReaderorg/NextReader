import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/features/speech/presentation/text_windows.dart';
import 'package:nextreader/features/speech/presentation/listening_viewport.dart';

import 'window_checks.dart' as checks;

void main() {
  test(
    'bounded UTF-16 partitions preserve whole graphemes',
    checks.verifyWindows,
  );
  test(
    'sparse progress index covers one million paragraphs',
    checks.verifyPositions,
  );
  testWidgets(
    'a distant jump renders only nearby windows and keeps tap offsets absolute',
    (tester) async {
      final text = 'First line.\nThen a new voice. 🐇\n' * 50000;
      final last = text.lastIndexOf('Then');
      int? tap;
      Widget content(int cursor) => MaterialApp(
        home: Scaffold(
          body: ListeningViewport(
            cursor: cursor,
            padding: const EdgeInsets.all(16),
            content: ChapterBody(
              text: text,
              focus: TextRange(start: cursor, end: cursor + 4),
              focusStyle: const TextStyle(color: Colors.purple),
              onTapOffset: (value) => tap = value,
            ),
          ),
        ),
      );
      await tester.pumpWidget(content(0));
      await tester.pumpAndSettle();
      await tester.pumpWidget(content(last));
      await tester.pumpAndSettle();
      final rows = tester.widgetList<ChapterBody>(find.byType(ChapterBody));
      expect(rows.length, lessThan(6));
      expect(
        rows.every((item) => item.text.length <= TextWindows.maximum),
        isTrue,
      );
      final focused = rows.singleWhere((item) => item.focus != null);
      expect(focused.focus!.textInside(focused.text), 'Then');
      focused.onTapOffset!(focused.focus!.start);
      expect(tap, last);
      await tester.pumpWidget(content(0));
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<ChapterBody>(find.byType(ChapterBody))
            .any((row) => row.text.startsWith('First line.')),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a caller can anchor at a distant variable-height row with no header or gutter',
    (tester) async {
      final scroll = ScrollController(keepScrollOffset: false);
      addTearDown(scroll.dispose);
      final built = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChapterList(
              controller: scroll,
              count: 200000,
              anchor: 170007,
              anchorPosition: .25,
              padding: EdgeInsets.zero,
              row: (context, index) {
                built.add(index);
                return SizedBox(
                  key: ValueKey(index),
                  height: index.isEven ? 40 : 100,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final anchor = find.byKey(const ValueKey(170007));
      final area = tester.getSize(find.byType(Scaffold));
      expect(tester.getTopLeft(anchor), Offset(0, area.height * .25));
      expect(tester.getSize(anchor).width, area.width);
      expect(built.length, lessThan(80));
      expect(built, contains(170006));
      expect(built, contains(170008));
      expect(built, isNot(contains(0)));
      expect(scroll.position.minScrollExtent, isNegative);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a forward only viewport starts at zero, without a reserved header',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChapterList(
              controller: scroll,
              count: 4,
              row: (_, i) => SizedBox(height: 160, child: Text('Chapter $i')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Chapter 0')).dy, 0);
      expect(scroll.position.minScrollExtent, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'highlighting is clipped before visible text spans are allocated',
    (tester) async {
      const color = Color(0xff994433);
      const chapter = ChapterBody(
        text: 'First\nThen\nLast',
        focus: TextRange(start: 7, end: 12),
        focusStyle: TextStyle(color: color),
      );
      final page = chapter.window(const TextRange(start: 6, end: 11));
      expect(page.focus, const TextRange(start: 1, end: 4));
      expect(page.spans, isNull);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: page)));
      final spans = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .textSpan!
          .children!
          .cast<TextSpan>();
      expect(spans.map((v) => v.text).join(), 'Then');
      expect(spans.last.style?.color, color);
      expect(spans.last.text, 'hen');
      const explicit = ChapterBody(
        text: 'Hello',
        focus: TextRange(start: 0, end: 2),
        focusStyle: TextStyle(color: color),
        spans: [
          TextSpan(
            text: 'Hello',
            style: TextStyle(color: Colors.blue),
          ),
        ],
      );
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: explicit)),
      );
      final existing = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .textSpan!
          .children!
          .cast<TextSpan>();
      expect(existing.single.style?.color, Colors.blue);
      expect(tester.takeException(), isNull);
    },
  );
}
