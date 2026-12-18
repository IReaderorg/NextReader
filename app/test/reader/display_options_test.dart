import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/settings.dart';

import 'display_checks.dart' show checkDisplayOptions;
import 'emphasis_checks.dart' show checkEmphasis;

void main() {
  test(
    'display options survive restart and malformed individual fields',
    checkDisplayOptions,
  );
  test('Grapheme weights preserve page-boundary word offsets', checkEmphasis);

  testWidgets(
    'bionic text keeps exact note offsets, active color and page clipping',
    (tester) async {
      final settings = ReadingPreferences(null);
      await settings.saveReaderOptions(
        const ReaderOptions(bionic: true, selectable: true),
      );
      const text = 'Ocean river\n👩‍👩‍👧‍👦ab';
      TextRange? annotated;
      final window = ChapterBody(
        text: text,
        onAnnotate: (range) => annotated = range,
        spans: const [
          TextSpan(text: 'O'),
          TextSpan(
            text: 'cean ri',
            style: TextStyle(backgroundColor: Colors.red),
          ),
          TextSpan(text: 'ver\n👩‍👩‍👧‍👦ab'),
        ],
      ).window(const TextRange(start: 2, end: 11));
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(home: Scaffold(body: window)),
        ),
      );
      SelectableText field() =>
          tester.widget<SelectableText>(find.byType(SelectableText));
      final spans = field().textSpan!.children!.cast<TextSpan>();
      expect(spans.map((e) => e.text).join(), text.substring(2, 11));
      expect(spans.first.text, 'e');
      expect(spans.first.style?.fontWeight, FontWeight.w600);
      expect(spans.first.style?.backgroundColor, Colors.red);
      expect(spans[1].style?.fontWeight, FontWeight.w300);
      window.onAnnotate!(const TextRange(start: 1, end: 4));
      expect(annotated, const TextRange(start: 3, end: 6));
      expect(field().enableInteractiveSelection, isTrue);
      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(selectable: false),
      );
      await tester.pumpAndSettle();
      expect(field().enableInteractiveSelection, isFalse);
    },
  );

  testWidgets(
    'reader display controls persist drag mode and reduced motion in RTL',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: SingleChildScrollView(
                child: ListenableBuilder(
                  listenable: settings,
                  builder: (context, _) =>
                      ReaderNavigationControls(settings: settings),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('Bionic Reading mode');
      await tap('Show Reading Time');
      await tap('Partial');
      await tap('Reduced Animations');
      expect(settings.readerOptions.bionic, isTrue);
      expect(settings.readerOptions.showReadingTime, isTrue);
      expect(settings.readerOptions.dragMode, DragMode.thumb);
      expect(settings.readerOptions.animate, isFalse);
      await tap('Show Scrollbar');
      expect(find.text('Partial'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
