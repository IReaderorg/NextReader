import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'a selection after indentation annotates the exact chapter range',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(
        const ReaderOptions(paragraphIndent: 8, selectable: true, bionic: true),
      );
      const chapter = 'First line\nTidal';
      const offset = 11;
      TextRange? annotation;
      final page = ChapterBody(
        text: chapter,
        onAnnotate: (range) => annotation = range,
      ).window(const TextRange(start: offset, end: chapter.length));
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: Scaffold(body: Center(child: page)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ChapterBody)).l10n;
      final state = tester.state<EditableTextState>(find.byType(EditableText));
      expect(state.textEditingValue.text, '    Tidal');
      final field = state.renderEditable;
      final caret = field.getLocalRectForCaret(const TextPosition(offset: 6));
      await tester.longPressAt(field.localToGlobal(caret.center));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.noteAdd));
      await tester.pumpAndSettle();
      expect(annotation, const TextRange(start: offset, end: chapter.length));
      expect(annotation!.textInside(chapter), 'Tidal');
    },
  );

  test('page continuations and blank lines keep their source offsets', () {
    const source = 'One long line\n\nTwo\nThree';
    const start = 4;
    final page = source.substring(start);
    final indent = ParagraphIndent(page, 8, (text: source, offset: start));
    final spans = indent.apply(const [
      TextSpan(text: 'long line\n\nT'),
      TextSpan(
        text: 'wo\nThree',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
    ])!;
    expect(
      spans.map((part) => part.text).join(),
      'long line\n\n    Two\n    Three',
    );
    for (var index = 0; index <= page.length; index++) {
      expect(indent.original(indent.display(index)), index);
    }
    final first = page.indexOf('Two');
    for (var pad = 0; pad <= 4; pad++) {
      expect(indent.original(first + pad), first);
    }
  });
}
