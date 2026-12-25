import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/settings.dart';

void main() {
  test('paragraph leading shares a style only within the same marked run', () {
    const first = 'Start\nA word\ne\u0301lan\n';
    const last = '🧑🏽‍🚀 one\nB two';
    const marker = TextStyle(backgroundColor: Colors.amber);
    final spans = ChapterBody.layoutSpans(
      first + last,
      const TextStyle(fontSize: 20, height: 1.55),
      TextScaler.linear(2),
      10,
      marks: const [
        TextSpan(text: first),
        TextSpan(text: last, style: marker),
      ],
    )!;
    expect(spans.map((span) => span.text).join(), first + last);
    final raised = spans.where((e) => e.style?.height != null).toList();
    expect(raised.map((e) => e.text), ['A', 'e\u0301', '🧑🏽‍🚀', 'B']);
    expect(raised.first.style!.height, 1.8);
    expect(raised.first.style!.backgroundColor, isNull);
    expect(raised.last.style!.backgroundColor, Colors.amber);
    expect(raised[0].style, same(raised[1].style));
    expect(raised[2].style, same(raised[3].style));
  });

  testWidgets(
    'paragraph spacing follows the font while preserving text and highlights',
    (tester) async {
      const text = 'One\nTwo\nThree';
      final settings = ReadingPreferences(null);
      // Compare source text and layout without decorative paragraph padding.
      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(paragraphIndent: 0),
      );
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
