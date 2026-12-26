import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/domain/bilingual.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';
import '../speech/playback_test.dart' show TestSpeech;

ReaderOptions _saved(ReaderOptions options, [Object? value = true]) {
  final data = jsonDecode(options.encode()) as Map;
  data['textShadow'] = value;
  return ReaderOptions.restore(jsonEncode(data));
}

void _check(TextStyle style, Color color) {
  final shadows = style.shadows;
  expect(shadows, hasLength(4));
  expect(
    shadows!.map((s) => s.offset),
    unorderedEquals(const [
      Offset(-1, 0),
      Offset(1, 0),
      Offset(0, -1),
      Offset(0, 1),
    ]),
  );
  for (final shadow in shadows) {
    expect(shadow.blurRadius, 0);
    expect(shadow.color, color.withValues(alpha: .85));
  }
}

TextStyle _style(WidgetTester tester) =>
    tester.widget<SelectableText>(find.byType(SelectableText).first).style!;

void main() {
  testWidgets(
    'static prose paints each text block once and keeps its wrapping',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final passage =
          'The tide carries the quiet boats back to the shore.\n' * 190;
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: localizedFeature(
            Scaffold(
              body: SingleChildScrollView(child: ChapterBody(text: passage)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final blocks = find.descendant(
        of: find.byType(ChapterBody),
        matching: find.byType(Text),
      );
      expect(blocks.evaluate().length, greaterThan(1));
      final before = tester.getSize(find.byType(ChapterBody));
      await settings.saveReaderOptions(_saved(settings.readerOptions));
      await tester.pumpAndSettle();
      final text = tester.widgetList<Text>(blocks);
      expect(
        text.map((t) => t.textSpan!.toPlainText()).join('\n'),
        '    The tide carries the quiet boats back to the shore.\n' * 190,
      );
      for (final block in text) {
        _check(block.style!, Colors.white);
      }
      expect(tester.getSize(find.byType(ChapterBody)), before);
    },
    semanticsEnabled: false,
  );

  testWidgets(
    'Colors saves the shadow choice across restart and E-Ink in narrow RTL',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(body: PreferencesSheet(settings: settings)),
          language: 'ar',
          scale: 1.6,
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(PreferencesSheet)).l10n;
      await tapVisible(tester, find.text(labels.readerColors));
      const title = 'ظلّ النص من الجهات الأربع';
      final text = find.text(title);
      await tester.scrollUntilVisible(
        text,
        120,
        scrollable: find
            .descendant(
              of: find.byKey(const PageStorageKey(('reader-settings', 2))),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(text, findsOneWidget);
      final tile = find.ancestor(
        of: text,
        matching: find.byType(SwitchListTile),
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tester.getSize(tile).height, greaterThanOrEqualTo(Space.target));
      expect(
        find.semantics.byLabel(title).evaluate().single,
        isSemantics(
          hasToggledState: true,
          isToggled: false,
          hasTapAction: true,
        ),
      );
      await tapVisible(tester, text);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await settings.applyPreset(ReaderPreset.all.singleWhere((p) => p.eInk));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      expect(find.textContaining('الحبر الإلكتروني'), findsOneWidget);
      await tapVisible(tester, text);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      await tapVisible(tester, text);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      final reopened = ReadingPreferences(store);
      addTearDown(reopened.dispose);
      await tester.pumpWidget(
        ReadingScope(
          preferences: reopened,
          child: localizedFeature(
            const Scaffold(body: ChapterBody(text: 'سطر واحد')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_style(tester).shadows, isNull);
      await reopened.update(palette: Palette.system);
      await tester.pumpAndSettle();
      _check(_style(tester), Colors.white);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide reader preferences can turn shadows off by keyboard without changing brightness',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await tester.binding.setSurfaceSize(const Size(1080, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await settings.saveReaderOptions(
        _saved(const ReaderOptions(customBrightness: true, brightness: 37)),
      );
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (_, _) => ReaderNavigationControls(settings: settings),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.ancestor(
        of: find.text('Sombra de texto en los cuatro lados'),
        matching: find.byType(SwitchListTile),
      );
      expect(tile, findsOneWidget);
      final control = tester.widget<SwitchListTile>(tile);
      expect(control.value, isTrue);
      bool focused() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<SwitchListTile>() ==
          control;
      for (var i = 0; i < 30 && !focused(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(focused(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(settings.readerOptions.windowBrightness, 37);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shadow follows the resolved ink and keeps prose selection and offsets',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      const original = ReaderOptions(
        paper: 0xff000000,
        ink: 0xff000000,
        selectable: true,
      );
      await settings.saveReaderOptions(_saved(original, 'true'));
      const passage = 'Rio 🛶\nUnder the moon.';
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: localizedFeature(
            Scaffold(
              body: ListenableBuilder(
                listenable: settings,
                builder: (_, _) => ReaderPaper(
                  settings: settings,
                  child: const ChapterBody(text: passage),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_style(tester).shadows, isNull);
      expect(_style(tester).color, Colors.white);
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      const range = TextSelection(baseOffset: 8, extentOffset: 10);
      field.widget.controller.selection = range;
      await tester.pump();
      expect(field.textEditingValue.selection, range);
      final before = tester.getSize(find.byType(SelectableText));
      await settings.saveReaderOptions(_saved(original));
      await tester.pumpAndSettle();
      _check(_style(tester), Colors.black);
      expect(tester.getSize(find.byType(SelectableText)), before);
      expect(field.textEditingValue.selection, range);
      expect(field.textEditingValue.text, '    Rio 🛶\n    Under the moon.');
      expect(range.textInside(field.textEditingValue.text), '🛶');
      // Neighboring grays either side of the reference luminance cutoff.
      for (final (ink, shadow) in [
        (0xffb2b2b2, Colors.white),
        (0xffb3b3b3, Colors.black),
      ]) {
        await settings.saveReaderOptions(
          settings.readerOptions.copyWith(ink: ink, bionic: true),
        );
        await tester.pumpAndSettle();
        _check(_style(tester), shadow);
      }
    },
  );

  testWidgets(
    'shadow on a bionic page does not repaginate or move the anchor',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      const options = ReaderOptions(mode: ReadingMode.paged, bionic: true);
      await settings.saveReaderOptions(options);
      final progress = <PageProgress>[];
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: localizedFeature(
            Scaffold(
              body: PagedChapter(
                content: ChapterBody(
                  text: 'Morning light spilled over the ridge.\n' * 52,
                ),
                initialFraction: .6,
                transitions: false,
                onBoundary: (_) {},
                onProgress: progress.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.widget<PageView>(find.byType(PageView)).controller;
      expect(progress.last.page, greaterThan(0));
      progress.clear();
      await settings.saveReaderOptions(_saved(options));
      await tester.pumpAndSettle();
      _check(_style(tester), Colors.white);
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller,
        same(page),
      );
      expect(progress, isEmpty);
    },
  );

  testWidgets(
    'infinite chapters use the reader shadow while listening keeps its own paper',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(
        _saved(
          const ReaderOptions(
            mode: ReadingMode.infinite,
            paper: 0xff000000,
            ink: 0xffffffff,
          ),
        ),
      );
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Local', 'Reader', const [
        (title: 'Start', text: 'Morning light.'),
        (title: 'End', text: 'Evening light.'),
      ]);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: localizedFeature(
            ReaderPage(
              book: book,
              library: library,
              chapters: await library.contents(book.id),
              start: 0,
              settings: settings,
            ),
          ),
        ),
      );
      final stream = find.byKey(const Key('reader-infinite'));
      final prose = find.descendant(
        of: stream,
        matching: find.byType(SelectableText),
      );
      await tester.pumpAndSettle();
      expect(stream, findsOneWidget);
      expect(prose, findsAtLeastNWidgets(2));
      for (final text in tester.widgetList<SelectableText>(prose)) {
        _check(text.style!, Colors.black);
      }
      await tester.pumpWidget(
        localizedFeature(
          SpeechSheet(
            chapter: const Narration(title: 'Start', text: 'Morning light.'),
            repository: TestSpeech(stream: Stream.value(const SpeechState())),
            settings: settings,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_style(tester).shadows, isNull);
    },
  );
}
