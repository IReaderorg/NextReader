import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/presentation/pagination.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const style = TextStyle(fontSize: 20, height: 1.5);
  const size = Size(312, 356);

  for (final direction in TextDirection.values) {
    test(
      'page breaks preserve original text, emoji and RTL offsets with $direction',
      () async {
        final chapter =
            ('Dawn 🌊 light combining e\u0301. العربية سطر\n\nنص شماره ۱۲۳. '
                '山の向こうに光が見える。 family 👩‍👩‍👦\n') *
            180;
        final pages = await paginateChapter(
          text: chapter,
          style: style,
          viewport: size,
          direction: direction,
          scaler: const TextScaler.linear(1.25),
          alignment: TextAlign.start,
        );
        expect(pages.count, greaterThan(10));
        final rebuilt = StringBuffer();
        for (var i = 0; i < pages.count; i++) {
          final range = pages.range(i);
          final slice = range.textInside(chapter);
          expect(slice, isNotEmpty);
          expect(pages.pageAt(range.start), i);
          expect(pages.pageAt(range.end - 1), i);
          expect(slice.runes, isNot(contains(0xfffd)));
          expect(slice.startsWith('\u0301'), isFalse);
          expect(
            slice.startsWith('\u200d') || slice.endsWith('\u200d'),
            isFalse,
          );
          rebuilt.write(slice);
          final visible = ChapterBody(text: chapter).window(range).text;
          final measured = TextPainter(
            text: TextSpan(text: visible, style: style),
            textDirection: direction,
            textScaler: const TextScaler.linear(1.25),
          )..layout(maxWidth: size.width);
          expect(
            measured.height,
            lessThanOrEqualTo(size.height + .01),
            reason: 'Page $i',
          );
          measured.dispose();
        }
        expect(rebuilt.toString(), chapter);
        expect(pages.pageAt(chapter.length), pages.count - 1);
      },
    );
  }

  test('small viewports and long unbroken lines always advance and can be cancelled', () async {
    final text = 'l' * 9600;
    final pages = await paginateChapter(
      text: text,
      style: style,
      viewport: const Size(140, 16),
      direction: TextDirection.ltr,
      scaler: TextScaler.noScaling,
      alignment: TextAlign.start,
    );
    expect(pages.count, greaterThan(50));
    expect(pages.range(pages.count - 1).end, text.length);
    await expectLater(
      paginateChapter(
        text: text,
        style: style,
        viewport: size,
        direction: TextDirection.ltr,
        scaler: TextScaler.noScaling,
        alignment: TextAlign.start,
        cancelled: () => true,
      ),
      throwsA(isA<PaginationCancelled>()),
    );
  });

  test('a clipped page preserves highlight styling and maps note offsets back to the whole chapter', () {
    TextRange? annotated;
    const highlight = TextStyle(backgroundColor: Color(0xffcccc00));
    final body = ChapterBody(
      text: 'one🌊two\nthree',
      spans: const [
        TextSpan(text: 'one'),
        TextSpan(text: '🌊two', style: highlight),
        TextSpan(text: '\nthree'),
      ],
      focus: const TextRange(start: 3, end: 7),
      onAnnotate: (range) => annotated = range,
    );
    final page = body.window(const TextRange(start: 5, end: 9));
    expect(page.text, 'two');
    expect(page.spans!.map((span) => span.text).join(), page.text);
    expect(page.spans!.first.style, highlight);
    expect(page.focus, const TextRange(start: 0, end: 2));
    page.onAnnotate!(const TextRange(start: 0, end: 3));
    expect(annotated, const TextRange(start: 5, end: 8));
  });

  test('illustrated positions stay ordered across repeated UTF-16 boundaries and reflow', () async {
    final text = 'Wave \u{1f30a} ' * 120;
    final offsets = [
      0,
      0,
      7,
      7,
      text.length ~/ 2,
      text.length,
      text.length,
      text.length,
      text.length,
    ];
    final positions = <double>[];
    for (final viewport in [size, const Size(170, 170)]) {
      final pages = await paginateChapter(
        text: text,
        imageOffsets: offsets,
        style: style,
        viewport: viewport,
        direction: TextDirection.rtl,
        scaler: TextScaler.noScaling,
        alignment: TextAlign.start,
      );
      var before = -1.0;
      for (var page = 0; page < pages.count; page++) {
        final fraction = pages.illustratedFraction(page);
        expect(fraction, greaterThan(before));
        expect(pages.illustratedPage(fraction), page);
        before = fraction;
      }
      expect(pages.illustratedFraction(0), 0);
      expect(before, 1);
      expect(pages.imageAt(pages.illustratedPage(.5)), 4);
      expect(pages.imageAt(pages.pageAt(7)), isNull);
      for (final (ordinal, offset) in offsets.indexed) {
        final page = pages.pageForImage(ordinal);
        expect(pages.range(page).start, offset);
        if (viewport == size) positions.add(pages.illustratedFraction(page));
        expect(pages.illustratedPage(positions[ordinal]), page);
      }
    }
  });
}
