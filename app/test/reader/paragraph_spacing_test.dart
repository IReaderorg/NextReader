import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'paragraph spacing follows the font while preserving text and highlights',
    (tester) async {
      const text = 'One\nTwo\nThree';
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: const MaterialApp(
            home: Scaffold(
              body: ChapterBody(
                text: text,
                spans: [
                  TextSpan(text: 'One\n'),
                  TextSpan(
                    text: 'Two\nThree',
                    style: TextStyle(backgroundColor: Colors.amber),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      expect(field.textEditingValue.text, text);
      final span = tester.widget<SelectableText>(find.byType(SelectableText));
      final reference = TextPainter(
        text: TextSpan(text: text, style: span.style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 680);
      addTearDown(reference.dispose);
      expect(
        field.renderEditable.size.height,
        closeTo(reference.height + 2 * settings.paragraphSpace, 1),
      );
    },
  );
}
