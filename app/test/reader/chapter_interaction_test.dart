import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'a page tap yields the exact source UTF-16 offset, while long press still selects',
    (tester) async {
      final tapped = <int>[];
      const chapter = 'Before.\nA🌊 test paragraph.\nAnd another.';
      final page = ChapterBody(
        text: chapter,
        onTapOffset: tapped.add,
      ).window(const TextRange(start: 8, end: 27));
      await tester.pumpWidget(
        ReadingScope(
          preferences: ReadingPreferences(null),
          child: MaterialApp(home: Scaffold(body: page)),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      final render = field.renderEditable;
      final cursor = render.getLocalRectForCaret(const TextPosition(offset: 6));
      final point = render.localToGlobal(cursor.center);
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(tapped, [14]);
      await tester.longPressAt(point);
      await tester.pumpAndSettle();
      expect(tapped, [14]);
      expect(find.text('Copy'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
