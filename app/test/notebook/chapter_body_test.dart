import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';

void main() {
  testWidgets(
    'a focused match in a long chapter scrolls to that line, not its enclosing paragraph',
    (tester) async {
      final text =
          '${'a short line\n' * 220}🌊 target\n${'a short line\n' * 80}';
      final start = text.indexOf('target');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                const Text('Heading'),
                ChapterBody(
                  text: text,
                  focus: TextRange(start: start, end: start + 6),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      final RenderEditable render = field.renderEditable;
      final caret = render.getLocalRectForCaret(TextPosition(offset: start));
      final y = render.localToGlobal(caret.center).dy;
      expect(y, inInclusiveRange(60, 400));
      expect(field.textEditingValue.text, text);
    },
  );

  testWidgets(
    'the normal copy menu includes an annotation action for a selection',
    (tester) async {
      TextRange? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ChapterBody(
                text: 'Tidal',
                onAnnotate: (range) => selected = range,
              ),
            ),
          ),
        ),
      );
      await tester.longPress(find.byType(SelectableText));
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Add note'), findsOneWidget);
      await tester.tap(find.text('Add note'));
      await tester.pumpAndSettle();
      expect(selected, const TextRange(start: 0, end: 5));
    },
  );
}
