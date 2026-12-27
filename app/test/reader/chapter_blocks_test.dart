import 'dart:ui' as ui;

import 'package:flutter/rendering.dart'
    show RenderEditable, RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../performance_test/fixtures.dart' show prose;

String _chapter(int count) => List.generate(count, (i) {
  final marker = switch (i % 5) {
    0 => 'e\u0301',
    1 => '🧑🏽‍🚀',
    2 => 'لَا',
    3 => '🇪🇸',
    _ => 'A',
  };
  return '$marker $i. The water gathers along a narrow shore. '
      'Light descends below the ridge and the boats turn back to port.';
}, growable: false).join('\n');

String _geometryText() => _chapter(180).replaceAll('20. ', '20.\n\n');

const _surface = ValueKey('chapter-viewport');

class _Page {
  final settings = ReadingPreferences(null);
  final scroll = ScrollController(keepScrollOffset: false);

  void dispose() {
    settings.dispose();
    scroll.dispose();
  }

  Future<void> show(
    WidgetTester tester,
    Widget body, {
    bool rtl = false,
    bool accessible = false,
    double? scale,
  }) async {
    // Compare source text and layout without decorative paragraph padding.
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(paragraphIndent: 0),
    );
    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                accessibleNavigation: accessible,
                textScaler: TextScaler.linear(scale ?? (rtl ? 1.4 : 1)),
              ),
              child: Directionality(
                textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                child: Scaffold(
                  body: RepaintBoundary(
                    key: _surface,
                    child: SingleChildScrollView(
                      controller: scroll,
                      child: body,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, bool enabled) async {
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(selectable: enabled),
    );
    await tester.pumpAndSettle();
  }
}

List<EditableTextState> _fields(WidgetTester tester) =>
    tester.stateList<EditableTextState>(find.byType(EditableText)).toList();

List<RenderParagraph> _blocks(WidgetTester tester) => tester
    .renderObjectList<RenderParagraph>(
      find.descendant(
        of: find.byType(ChapterBody),
        matching: find.byType(RichText),
      ),
    )
    .toList();

String _text(RenderBox render) => render is RenderParagraph
    ? render.text.toPlainText()
    : (render as RenderEditable).plainText;

Offset _caret(RenderBox render, int offset) {
  final position = TextPosition(offset: offset);
  if (render is RenderParagraph) {
    final offset = render.getOffsetForCaret(
      position,
      const Rect.fromLTWH(0, 0, 2, 0),
    );
    return render.localToGlobal(
      offset + Offset(0, render.getFullHeightForCaret(position) / 2),
    );
  }
  final point = (render as RenderEditable).getLocalRectForCaret(position);
  return render.localToGlobal(point.centerLeft);
}

Rect _glyph(RenderBox render, int offset) {
  final range = TextSelection(baseOffset: offset, extentOffset: offset + 1);
  if (render is RenderParagraph) {
    final box = render.getBoxesForSelection(range).single;
    return box.toRect().shift(render.localToGlobal(Offset.zero));
  }
  render as RenderEditable;
  // Native selection highlights include inter-line spacing except at the
  // outside edges. Compare tight glyph bounds and restore the paint policy.
  final saved = render.selectionHeightStyle;
  try {
    render.selectionHeightStyle = ui.BoxHeightStyle.tight;
    final box = render.getBoxesForSelection(range).single;
    return box.toRect().shift(render.localToGlobal(Offset.zero));
  } finally {
    render.selectionHeightStyle = saved;
  }
}

Future<List<int>> _paint(WidgetTester tester, _Page page, double y) async {
  page.scroll.jumpTo(y);
  await tester.pumpAndSettle();
  expect(page.scroll.offset, y);
  final frame = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_surface),
  );
  final pixels = await tester.runAsync(() async {
    final image = await frame.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return rgba.buffer.asUint32List(
        rgba.offsetInBytes,
        rgba.lengthInBytes ~/ 4,
      );
    } finally {
      image.dispose();
    }
  });
  final width = frame.size.width.toInt();
  final height = frame.size.height.toInt();
  expect(pixels!.length, width * height);
  // A pair of empty pictures would also compare equal.
  for (final row in [0, height ~/ 2]) {
    final half = pixels.getRange(row * width, (row + height ~/ 2) * width);
    expect(half.any((pixel) => pixel != half.first), isTrue);
  }
  return pixels;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // The test font's uniform widths can hide a change to the caret reserve.
    final lora = FontLoader('Lora')
      ..addFont(rootBundle.load('assets/fonts/Lora.ttf'));
    final arabic = FontLoader('NotoNaskhArabic')
      ..addFont(rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'));
    await Future.wait([lora.load(), arabic.load()]);
  });

  for (final (name, text, rtl, direction) in [
    (
      'Latin first',
      'Sunrise over the hill.\n\nدر کنار رودخانه',
      true,
      TextDirection.ltr,
    ),
    (
      'Persian first',
      '12. از کنار رودخانه.\n\nThe end.',
      false,
      TextDirection.rtl,
    ),
    ('emoji before Persian', '🌊 از کنار رودخانه.', false, TextDirection.rtl),
    ('Persian numerals before Latin', '۱۲. Sunrise.', true, TextDirection.ltr),
    ('neutral only', '123 ...', true, TextDirection.rtl),
  ]) {
    testWidgets('chapter punctuation follows $direction with $name', (
      tester,
    ) async {
      final page = _Page();
      addTearDown(page.dispose);
      await page.show(tester, ChapterBody(text: text), rtl: rtl);
      final field = _fields(tester).single;
      final editable = field.renderEditable;
      expect(editable.textDirection, direction);
      expect(editable.plainText, text);
      if (text.startsWith('Sunrise')) {
        final dot = text.indexOf('.');
        expect(
          _glyph(editable, dot).left,
          greaterThan(_glyph(editable, 0).left),
        );
      }
      await page.select(tester, true);
      expect(_fields(tester).single.textEditingValue.text, text);
      expect(_fields(tester).single.renderEditable.textDirection, direction);
    }, semanticsEnabled: false);
  }

  testWidgets('RTL prose keeps a single layout in a left-to-right interface', (
    tester,
  ) async {
    final page = _Page();
    addTearDown(page.dispose);
    final text = 'فصل اول\n${prose(420)}';
    await page.show(tester, ChapterBody(text: text));
    expect(
      _fields(tester).single.renderEditable.textDirection,
      TextDirection.rtl,
    );
    expect(_fields(tester).single.textEditingValue.text, text);
  }, semanticsEnabled: false);

  testWidgets(
    'long noninteractive prose does not mount editable fields while scrolling',
    (tester) async {
      final page = _Page();
      addTearDown(page.dispose);
      final text = '1\n${prose(420)}';
      await page.show(tester, ChapterBody(text: text));
      expect(find.byType(EditableText), findsNothing);
      final blocks = _blocks(tester);
      expect(blocks.length, inInclusiveRange(2, 16));
      expect(blocks.map(_text).join('\n'), text);
      // The fixture's short, uniform paragraphs allow every paint block to
      // stay within 3 Ki UTF-16 units without cutting a paragraph in half.
      expect(
        blocks.map((block) => _text(block).length),
        everyElement(lessThanOrEqualTo(3072)),
      );
      final extent = page.scroll.position.maxScrollExtent;
      page.scroll.jumpTo(extent * .67);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      await page.select(tester, true);
      expect(_fields(tester).single.textEditingValue.text, text);
      expect(page.scroll.position.maxScrollExtent, closeTo(extent, 1));
      expect(page.scroll.offset, closeTo(extent * .67, 1));
    },
    semanticsEnabled: false,
  );

  for (final (width, alignment) in [
    (320.0, ProseAlignment.justify),
    (1024.0, ProseAlignment.center),
  ]) {
    testWidgets('large text keeps wrapping and selection ownership at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final page = _Page();
      addTearDown(page.dispose);
      final text = _geometryText();
      await page.settings.saveReaderOptions(
        ReaderOptions(alignment: alignment),
      );
      await page.show(
        tester,
        SelectionArea(
          child: DefaultTextStyle.merge(
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            child: ChapterBody(text: text),
          ),
        ),
        scale: 1.8,
      );
      final blocks = _blocks(tester);
      expect(blocks.length, greaterThan(1));
      expect(blocks.every((block) => block.registrar == null), isTrue);
      expect(blocks.map(_text).join('\n'), text);
      final extent = page.scroll.position.maxScrollExtent;
      await page.select(tester, true);
      expect(_fields(tester).single.textEditingValue.text, text);
      expect(page.scroll.position.maxScrollExtent, closeTo(extent, 1));
    }, semanticsEnabled: false);
  }

  for (final alignment in ProseAlignment.values) {
    testWidgets('short lines stay in place when selecting with $alignment', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(354, 718));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final page = _Page();
      addTearDown(page.dispose);
      await page.settings.saveReaderOptions(
        ReaderOptions(alignment: alignment),
      );
      final text = List.generate(
        900,
        (i) => i < 400 ? 'A short line.' : 'The water rises.',
      ).join('\n');
      await page.show(tester, ChapterBody(text: text));
      final blocks = _blocks(tester);
      expect(blocks.length, greaterThan(1));
      expect(blocks.map(_text).join('\n'), text);
      final extent = page.scroll.position.maxScrollExtent;
      final restored = (extent * .67).roundToDouble();
      final before = await _paint(tester, page, restored);
      final starts = <int, Rect>{};
      int offset = 0;
      for (final block in blocks) {
        starts[offset] = _glyph(block, 0);
        offset += _text(block).length + 1;
      }
      await page.select(tester, true);
      final field = _fields(tester).single;
      expect(field.textEditingValue.text, text);
      expect(page.scroll.position.maxScrollExtent, extent);
      expect(page.scroll.offset, restored);
      for (final start in starts.entries) {
        expect(
          _glyph(field.renderEditable, start.key),
          rectMoreOrLessEquals(start.value, epsilon: 1),
          reason: 'initial glyph at UTF-16 position ${start.key}',
        );
      }
      final after = await _paint(tester, page, restored);
      expect(after.length, before.length);
      var differences = 0;
      for (var i = 0; i < before.length; i++) {
        if (before[i] != after[i]) differences++;
      }
      expect(differences, 0);
    }, semanticsEnabled: false);
  }

  testWidgets(
    'bounded blocks restore one read-only chapter when semantics starts',
    (tester) async {
      final page = _Page();
      addTearDown(page.dispose);
      final text = _chapter(420);
      await page.show(tester, ChapterBody(text: text));
      final fields = _blocks(tester);
      expect(fields.length, inInclusiveRange(2, 16));
      expect(fields.map(_text).join('\n'), text);
      expect(find.byType(SelectableText), findsNothing);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpAndSettle();
        expect(_fields(tester).single.textEditingValue.text, text);
        expect(
          find.semantics.byValue(text).evaluate().single,
          isSemantics(isTextField: true, isReadOnly: true, isMultiline: true),
        );
      } finally {
        semantics.dispose();
      }
      await tester.pumpAndSettle();
      expect(_blocks(tester).length, fields.length);
      expect(page.scroll.position.maxScrollExtent, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
    semanticsEnabled: false,
  );

  testWidgets(
    'mixed direction paragraphs stay intact without disabling later LTR breaks',
    (tester) async {
      final page = _Page();
      addTearDown(page.dispose);
      final mixed = List.generate(
        100,
        (i) =>
            'Chapter $i opens with a walk past the harbor. '
            'The last words change direction. در کنار دریا.',
      );
      final tail = _chapter(130);
      final text = '${mixed.join('\n')}\n$tail';
      await page.show(tester, ChapterBody(text: text));
      final fields = _blocks(tester);
      expect(fields.length, greaterThan(1));
      final first = _text(fields.first);
      expect(first, startsWith('${mixed.join('\n')}\n'));
      expect(fields.map(_text).join('\n'), text);

      const directionalOverride =
          'A paragraph with \u202eoverridden\u202c punctuation.';
      final controls = List.filled(200, directionalOverride).join('\n');
      await page.show(tester, ChapterBody(text: controls));
      expect(_fields(tester).single.textEditingValue.text, controls);
    },
    semanticsEnabled: false,
  );

  for (final rtl in [false, true]) {
    testWidgets(
      'hard breaks retain line positions and scroll restoration with rtl=$rtl',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(354, 718));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final page = _Page();
        addTearDown(page.dispose);
        final text = _geometryText();
        await page.show(tester, ChapterBody(text: text), rtl: rtl);
        final List<RenderBox> fields = rtl
            ? [_fields(tester).single.renderEditable]
            : _blocks(tester);
        if (rtl) {
          expect(_text(fields.single), text);
        } else {
          expect(fields.length, greaterThan(1));
        }
        final glyphs = <int, Rect>{};
        final points = <int, Offset>{};
        int start = 0;
        for (final field in fields) {
          final value = _text(field);
          final length = value.length;
          for (final end in RegExp(r'\.(?:\n|$)').allMatches(value)) {
            glyphs[start + end.start] = _glyph(field, end.start);
            points[start + end.start] = _caret(field, end.start);
          }
          points[start] = _caret(field, 0);
          points[start + length - 1] = _caret(field, length - 1);
          start += length + 1;
        }
        final extent = page.scroll.position.maxScrollExtent;
        await page.select(tester, true);
        final single = _fields(tester).single;
        expect(single.textEditingValue.text, text);
        expect(page.scroll.position.maxScrollExtent, closeTo(extent, 1));
        for (final point in points.entries) {
          final actual = _caret(single.renderEditable, point.key);
          expect(actual.dx, closeTo(point.value.dx, 1));
          expect(actual.dy, closeTo(point.value.dy, 1));
        }
        for (final glyph in glyphs.entries) {
          expect(
            _glyph(single.renderEditable, glyph.key),
            rectMoreOrLessEquals(glyph.value, epsilon: 1),
            reason: 'period at UTF-16 offset ${glyph.key}',
          );
        }
        final restored = extent * .67;
        page.scroll.jumpTo(restored);
        await tester.pumpAndSettle();
        await page.select(tester, false);
        expect(page.scroll.offset, closeTo(restored, 1));
        expect(page.scroll.position.maxScrollExtent, closeTo(extent, 1));
        expect(tester.takeException(), isNull);
      },
      semanticsEnabled: false,
    );
  }

  testWidgets(
    'the same pixels are painted above and below each LTR block break',
    (tester) async {
      const viewport = Size(354, 180);
      await tester.binding.setSurfaceSize(viewport);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final page = _Page();
      addTearDown(page.dispose);
      final text = _geometryText();
      await page.show(tester, ChapterBody(text: text));
      final fields = _blocks(tester);
      expect(fields.length, greaterThan(1));
      final offsets = <int, double>{};
      var start = 0;
      for (final field in fields.take(fields.length - 1)) {
        final length = _text(field).length;
        final period = start + length - 1;
        expect(text.substring(period, period + 2), '.\n');
        final caret = _caret(field, length - 1);
        offsets[period] = (caret.dy - viewport.height / 3).roundToDouble();
        start += length + 1;
      }
      final pictures = <int, List<int>>{};
      for (final edge in offsets.entries) {
        pictures[edge.key] = await _paint(tester, page, edge.value);
      }
      await page.select(tester, true);
      expect(_fields(tester).single.textEditingValue.text, text);
      for (final edge in offsets.entries) {
        final expected = pictures[edge.key]!;
        final actual = await _paint(tester, page, edge.value);
        expect(actual.length, expected.length);
        var differences = 0;
        for (var i = 0; i < actual.length; i++) {
          if (actual[i] != expected[i]) differences++;
        }
        expect(differences, 0, reason: 'pixels near UTF-16 offset ${edge.key}');
      }
      expect(tester.takeException(), isNull);
    },
    semanticsEnabled: false,
  );

  testWidgets(
    'enabling selection restores one range across block boundaries for note creation',
    (tester) async {
      final page = _Page();
      addTearDown(page.dispose);
      final text = _chapter(160);
      TextRange? note;
      await page.show(
        tester,
        ChapterBody(text: text, onAnnotate: (value) => note = value),
      );
      final fields = _blocks(tester);
      expect(fields.length, greaterThan(1));
      final split = _text(fields.first).length;
      expect(text.codeUnitAt(split), 10);
      await page.select(tester, true);
      final field = _fields(tester).single;
      final view = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(view.enableInteractiveSelection, isTrue);
      final end = text.indexOf(' ', split + 1);
      final selection = TextSelection(baseOffset: split - 4, extentOffset: end);
      tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .selection =
          selection;
      await tester.pump();
      final toolbar = view.contextMenuBuilder!(
        field.context,
        field,
      ) as AdaptiveTextSelectionToolbar;
      toolbar.buttonItems!.last.onPressed!();
      expect(note, TextRange(start: selection.start, end: selection.end));
      expect(note!.textInside(text), selection.textInside(text));
      expect(tester.takeException(), isNull);
    },
    semanticsEnabled: false,
  );

  testWidgets(
    'annotations, translated text, speech, assistive navigation and pages retain exact source content',
    (tester) async {
      final page = _Page();
      addTearDown(page.dispose);
      final text = _chapter(150);
      final mark = text.indexOf('🧑🏽‍🚀');
      final end = mark + '🧑🏽‍🚀'.length;
      final highlighted = ChapterBody(
        text: text,
        spans: [
          TextSpan(text: text.substring(0, mark)),
          TextSpan(
            text: text.substring(mark, end),
            style: const TextStyle(backgroundColor: Colors.amber),
          ),
          TextSpan(text: text.substring(end)),
        ],
      );
      await page.show(tester, highlighted);
      expect(_fields(tester).single.textEditingValue.text, text);
      final rich = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(
        rich.textSpan!.children!.whereType<TextSpan>().any(
          (span) =>
              span.text == '🧑🏽‍🚀' &&
              span.style?.backgroundColor == Colors.amber,
        ),
        isTrue,
      );

      final spoken = ChapterBody(text: text, onTapOffset: (_) {});
      await page.show(tester, spoken);
      expect(_fields(tester).single.textEditingValue.text, text);

      final plain = ChapterBody(text: text);
      await page.show(tester, plain, accessible: true);
      expect(_fields(tester).single.textEditingValue.text, text);
      final window = plain.window(TextRange(start: mark, end: text.length));
      await page.show(tester, window);
      expect(
        _fields(tester).single.textEditingValue.text,
        text.substring(mark),
      );

      const prefix = 'ترجمه\n';
      await page.show(tester, ChapterBody(text: prefix + text), rtl: true);
      expect(
        _fields(tester).map((field) => field.textEditingValue.text).join('\n'),
        prefix + text,
      );
      await page.settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.infinite, paragraphIndent: 0),
      );
      await tester.pumpAndSettle();
      expect(_fields(tester).single.textEditingValue.text, prefix + text);
      expect(tester.takeException(), isNull);
    },
    semanticsEnabled: false,
  );
}
