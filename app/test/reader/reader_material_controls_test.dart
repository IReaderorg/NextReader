import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void _expectTransientInput(WidgetTester tester, TextInputAction action) {
  final input = tester.testTextInput;
  expect(input.hasAnyClients, isTrue);
  expect(input.setClientArgs!['inputAction'], action.toString());
  // A web autofill form can outlive the Flutter widget and its input client.
  expect(input.setClientArgs!.containsKey('autofill'), isFalse);
}

void main() {
  testWidgets('English titles align with an RTL reader and its toolbar ink', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final progress = ValueNotifier(.25);
    addTearDown(progress.dispose);
    final theme = ReaderDesign.theme(
      Palette.system,
      Brightness.light,
      customToolbar: const Color(0xff17181a),
    );
    await tester.pumpWidget(
      localizedFeature(
        Theme(
          data: theme,
          child: Scaffold(
            body: ReaderTopBar(
              title: 'Quiet harbor',
              bookmarked: false,
              onBookmark: () {},
              onActions: () {},
              onFind: () {},
              counter: const ReaderCounter(index: 0, count: 12, pages: null),
            ),
            bottomNavigationBar: ReaderNavigationBar(
              index: 0,
              count: 12,
              chapterTitle: 'North wind',
              progress: progress,
              seek: (_) {},
              jumpToChapter: (_) {},
              previous: null,
              next: () {},
              chapters: () {},
            ),
          ),
        ),
        language: 'ar',
        scale: 1.6,
      ),
    );
    await tester.pumpAndSettle();
    for (final name in ['Quiet harbor', 'North wind']) {
      final label = tester.widget<Text>(find.text(name));
      expect(label.textDirection, TextDirection.ltr);
      expect(label.textAlign, TextAlign.right);
      expect(label.overflow, TextOverflow.ellipsis);
    }
    final count = tester.widget<Text>(find.byKey(const Key('reader-position')));
    expect(count.style?.color, theme.appBarTheme.foregroundColor);
    final s = tester.element(find.byType(ReaderTopBar)).l10n;
    await tester.tap(find.byTooltip(s.readerSeekText));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-progress')), findsOneWidget);
    expect(progress.value, .25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Find and match number keep the IME but omit autofill', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final field = FocusNode();
    addTearDown(field.dispose);
    final search = ChapterFind.prepared(
      bookId: 1,
      index: 0,
      original: 'North North',
      title: 'Compass',
      current: () => true,
      lookup: (_, _, _) async => (
        hits: const [
          (index: 0, title: '', start: 0, end: 5, excerpt: ''),
          (index: 0, title: '', start: 6, end: 11, excerpt: ''),
        ],
        next: null,
      ),
    );
    addTearDown(search.dispose);
    var open = true;
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => open
                ? ChapterFindBar(
                    search: search,
                    field: field,
                    onClose: () => setState(() => open = false),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(ChapterFindBar)).l10n;
    _expectTransientInput(tester, TextInputAction.search);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'North',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    expect(search.query, isEmpty);
    tester.testTextInput.enterText('North');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(search.number, 1);

    await tester.tap(find.byTooltip(s.readingFlowGoToMatch));
    await tester.pumpAndSettle();
    _expectTransientInput(tester, TextInputAction.done);
    tester.testTextInput.enterText('2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(search.number, 2);
    expect(field.hasPrimaryFocus, isTrue);
    _expectTransientInput(tester, TextInputAction.search);
    expect(search.query, 'North');

    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(ChapterFindBar), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('Escape after a font change closes only the current sheet', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () =>
                  sheet<void>(context, PreferencesSheet(settings: settings)),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final panel = find.byType(PreferencesSheet);
    final labels = tester.element(panel).l10n;
    await tester.tap(find.byTooltip(labels.searchSettings));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      labels.fontSize,
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    final oldSize = settings.size;
    final plus = find.byTooltip(labels.readerIncreaseSize);
    await tester.ensureVisible(plus);
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(plus));
    await mouse.down(tester.getCenter(plus));
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(settings.size, oldSize + 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.text('Open').hitTestable(), findsOneWidget);
    await mouse.removePointer();
  });

  testWidgets('RTL reader keeps the active seek mode when shortcuts reflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 800);
    addTearDown(tester.view.reset);
    final progress = ValueNotifier(.36);
    addTearDown(progress.dispose);
    final actions = <String>[];
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          bottomNavigationBar: ReaderNavigationBar(
            index: 2,
            count: 10,
            chapterTitle: 'Quiet harbor',
            progress: progress,
            seek: (_) => actions.add('seek'),
            jumpToChapter: (_) => actions.add('jump'),
            previous: () {},
            next: () {},
            chapters: () => actions.add('chapters'),
            onListen: () => actions.add('listen'),
            onSettings: () => actions.add('settings'),
          ),
        ),
        language: 'ar',
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(ReaderNavigationBar)).l10n;
    final chapters = find.byKey(const Key('reader-chapters'));
    final slider = find.byKey(const Key('reader-progress'));
    await tester.tap(find.byTooltip(s.readerSeekText));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(chapters).top,
      greaterThanOrEqualTo(tester.getRect(slider).bottom),
    );
    tester.view.physicalSize = const Size(720, 400);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(chapters).right,
      lessThanOrEqualTo(tester.getRect(slider).left),
    );
    await tester.tap(chapters);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(chapters).top,
      greaterThanOrEqualTo(tester.getRect(slider).bottom),
    );
    expect(tester.widget<Slider>(slider).value, .36);
    await tester.tap(find.widgetWithIcon(TextButton, Icons.headphones_rounded));
    await tester.tap(find.widgetWithIcon(TextButton, Icons.tune_rounded));
    expect(actions, ['chapters', 'listen', 'settings']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings finder still reveals section and destination labels', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(body: PreferencesSheet(settings: settings)),
        language: 'ar',
        scale: 1.6,
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(PreferencesSheet)).l10n;
    for (final (term, heading) in [
      (s.displaySettings, s.displaySettings),
      (s.translationManage, s.translationManage),
      (s.readerTranslationOrigin, s.translationSettingsTitle),
      (s.readerPresets, s.readerPresets),
    ]) {
      await tester.tap(find.byTooltip(s.searchSettings));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, term);
      await tester.pumpAndSettle();
      _expectTransientInput(tester, TextInputAction.search);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.text(heading).hitTestable(), findsOneWidget, reason: term);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('filtered reader actions keep their identity in both layouts', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [320.0, 720.0]) {
      tester.view.physicalSize = Size(width, 720);
      String? selected;
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: Builder(
              builder: (context) {
                final s = context.l10n;
                return FilledButton(
                  onPressed: () async {
                    selected = await sheet<String>(
                      context,
                      ReaderActionSheet(
                        groups: [
                          (
                            s.chapter,
                            [
                              ('notes', Icons.edit_note_rounded, s.bookNotes),
                              ('reload', Icons.refresh, s.readerReloadChapter),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                  child: Text(s.readerActions),
                );
              },
            ),
          ),
          scale: width < 400 ? 1.6 : 1,
        ),
      );
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byType(FilledButton));
      final s = tester.element(find.byType(ReaderActionSheet)).l10n;
      final notes = find.byKey(const ValueKey('reader-action-notes'));
      final reload = find.byKey(const ValueKey('reader-action-reload'));
      expect(
        tester.getCenter(notes).dy == tester.getCenter(reload).dy,
        width > 400,
      );
      await tapVisible(tester, find.byTooltip(s.search));
      await tester.enterText(find.byType(TextField), s.bookNotes);
      await tester.pumpAndSettle();
      expect(reload, findsNothing);
      await tapVisible(tester, notes);
      expect(selected, 'notes');
      expect(tester.takeException(), isNull);
    }
  });
}
