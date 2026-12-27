import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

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
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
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
