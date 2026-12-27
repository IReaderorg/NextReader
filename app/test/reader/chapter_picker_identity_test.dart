import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_drawer.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../l10n/feature_locale.dart';

const _current = 92;

Future<({AppStrings labels, List<int?> results})> _open(
  WidgetTester tester, {
  String language = 'es',
  Size viewport = const Size(340, 720),
  int count = 174,
  int current = _current,
  bool search = true,
  String? firstTitle,
  String Function(int)? titleAt,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(viewport);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final chapters = <ChapterInfo>[
    for (var index = 0; index < count; index++)
      (
        title: titleAt != null
            ? titleAt(index)
            : index == 0 && firstTitle != null
            ? firstTitle
            : index % 4 == 0
            ? 'Echo'
            : 'Part ${index + 1}',
        available: true,
        wasRead: false,
        bookmarked: false,
        addedAt: 0,
        uploadedAtMs: null,
      ),
  ];
  final results = <int?>[];
  await tester.pumpWidget(
    localizedFeature(
      Scaffold(
        drawer: ChapterDrawer(
          chapters: chapters,
          current: current,
          marks: List.generate(chapters.length, (i) => i == 172),
          onSelect: results.add,
        ),
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => Scaffold.of(context).openDrawer(),
            child: const Text('Open'),
          ),
        ),
      ),
      language: language,
      scale: 1.25,
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.text('Open'));
  expect(find.byKey(ValueKey(current)).hitTestable(), findsOneWidget);
  final labels = tester.element(find.byType(ChapterDrawer)).l10n;
  if (search) await tapVisible(tester, find.byTooltip(labels.searchChapters));
  return (labels: labels, results: results);
}

void main() {
  for (final language in ['en', 'ar']) {
    testWidgets(
      'drawer Escape dismisses focused search before jump and close ($language)',
      (tester) async {
        final picker = await _open(
          tester,
          language: language,
          viewport: const Size(320, 640),
          count: 12,
          current: 0,
          search: false,
          titleAt: (i) => 'North ${(i + 1).toString().padLeft(2, '0')}',
        );
        final drawer = find.byType(ChapterDrawer);
        final scaffold = Scaffold.of(tester.element(drawer));
        final locate = find.byTooltip(picker.labels.bookJump);
        final field = find.byType(TextField);
        Future<void> shortcut(LogicalKeyboardKey key) async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(key);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
        }

        Future<void> type(String text) async {
          // Do not use tester.enterText here. It would acquire focus even
          // if the keyboard shortcut had failed to focus the editor.
          expect(
            tester.widget<TextField>(field).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          expect(tester.testTextInput.hasAnyClients, isTrue);
          expect(
            tester.testTextInput.setClientArgs!.containsKey('autofill'),
            isFalse,
          );
          tester.testTextInput.enterText(text);
          await tester.pumpAndSettle();
        }

        await shortcut(LogicalKeyboardKey.keyF);
        await type('North 09');
        expect(find.byKey(const ValueKey(8)).hitTestable(), findsOneWidget);
        expect(find.text('North 01'), findsNothing);
        expect(
          tester.widget<TextField>(field).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        expect(locate.hitTestable(), findsOneWidget);
        expect(field, findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.text('North 01').hitTestable(), findsOneWidget);
        expect(picker.results, isEmpty);

        await shortcut(LogicalKeyboardKey.keyG);
        await type('11');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isTrue);
        expect(field, findsNothing);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.text('North 11').hitTestable(), findsOneWidget);
        expect(picker.results, isEmpty);
        final dialog = showDialog<void>(
          context: tester.element(drawer),
          builder: (_) => const AlertDialog(title: Text('Review')),
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Review'), findsNothing);
        await dialog;
        expect(scaffold.isDrawerOpen, isTrue);
        expect(find.text('North 11').hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(scaffold.isDrawerOpen, isFalse);
        expect(picker.results, isEmpty);
      },
    );
  }

  testWidgets('the open chapter drawer follows the global theme', (
    tester,
  ) async {
    final drawer = ChapterDrawer(
      chapters: const [
        (
          title: 'The Western Buoy',
          available: true,
          wasRead: false,
          bookmarked: true,
          addedAt: 0,
          uploadedAtMs: null,
        ),
      ],
      current: 0,
      onSelect: (_) {},
    );
    for (final theme in [
      ReaderDesign.theme(Palette.paper, Brightness.light),
      ReaderDesign.theme(
        Palette.system,
        Brightness.dark,
        pluginScheme: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: Brightness.dark,
        ),
      ),
      ReaderDesign.theme(Palette.ink, Brightness.light),
    ]) {
      await tester.pumpWidget(
        localizedFeature(Theme(data: theme, child: drawer)),
      );
      await tester.pumpAndSettle();
      final colors = theme.colorScheme;
      final accent = colors.surface == colors.surfaceContainerHighest
          ? colors.onSurface
          : colors.primary;
      expect(
        tester.widget<Drawer>(find.byType(Drawer)).backgroundColor,
        theme.drawerTheme.backgroundColor ?? colors.surface,
      );
      expect(
        tester.widget<Text>(find.text('The Western Buoy')).style?.color,
        accent,
      );
      for (final icon in [Icons.bookmark_rounded, Icons.check_circle_rounded]) {
        expect(tester.widget<Icon>(find.byIcon(icon)).color, accent);
      }
    }
  });

  testWidgets('a short chapter drawer fills the screen and starts at the top', (
    tester,
  ) async {
    const viewport = Size(1917, 897);
    final picker = await _open(
      tester,
      viewport: viewport,
      count: 3,
      current: 2,
      search: false,
    );
    final list = find.byType(ChapterList);
    expect(tester.getBottomLeft(list).dy, viewport.height);
    void expectFirst(int index) {
      expect(
        tester.getTopLeft(find.byKey(ValueKey(index))),
        tester.getTopLeft(list),
      );
      expect(find.byKey(const ValueKey(2)).hitTestable(), findsOneWidget);
    }

    expectFirst(0);
    await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
    expectFirst(0);
    await tapVisible(tester, find.byTooltip(picker.labels.reverseChapterOrder));
    expectFirst(2);
  });

  testWidgets('an early selection leaves no gap above a long RTL list', (
    tester,
  ) async {
    await _open(tester, language: 'ar', current: 1, search: false);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey(0))),
      tester.getTopLeft(find.byType(ChapterList)),
    );
  });

  testWidgets('a wrapped title cannot hide the selected chapter', (
    tester,
  ) async {
    final picker = await _open(
      tester,
      count: 3,
      current: 2,
      search: false,
      firstTitle: 'Long chapter title ' * 60,
    );
    await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
    await tapVisible(tester, find.byKey(const ValueKey(2)));
    expect(picker.results, [2]);
  });

  testWidgets('a drawer tap released while inactive cannot open a chapter', (
    tester,
  ) async {
    final picker = await _open(tester, count: 3, current: 0, search: false);
    final row = find.byKey(const ValueKey(1)).hitTestable();
    final touch = await tester.startGesture(tester.getCenter(row));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await touch.up();
    await tester.pumpAndSettle();
    expect(picker.results, isEmpty);
    expect(row, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tapVisible(tester, row);
    expect(picker.results, [1]);
  });

  testWidgets('jump recenters the current duplicate after scrolling away', (
    tester,
  ) async {
    final picker = await _open(tester);
    final current = find.byKey(const ValueKey(_current)).hitTestable();
    await tester.drag(find.byType(ChapterList), const Offset(0, -870));
    await tester.pumpAndSettle();
    expect(current, findsNothing);
    await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
    expect(current, findsOneWidget);
    await tapVisible(tester, current);
    expect(picker.results, [_current]);
  });

  testWidgets(
    'jump in reversed search results retains the query and original ordinal',
    (tester) async {
      final picker = await _open(tester, language: 'ar');
      final field = find.byType(TextField);
      await tester.enterText(field, ' eCHo ');
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      final current = find.byKey(const ValueKey(_current)).hitTestable();
      expect(current, findsNothing);
      await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
      expect(current, findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        ' eCHo ',
      );
      final next = find.text(picker.labels.formatNumber(_current - 4 + 1));
      expect(next.hitTestable(), findsOneWidget);
      await tapVisible(tester, next);
      expect(picker.results, [_current - 4]);
    },
  );

  testWidgets(
    'jump clears a search that hides the current chapter, without dropping reverse order',
    (tester) async {
      final picker = await _open(tester);
      final field = find.byType(TextField);
      await tester.enterText(field, 'absent');
      await tester.pumpAndSettle();
      expect(find.text(picker.labels.noMatchesFound), findsOneWidget);
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
      final current = find.byKey(const ValueKey(_current)).hitTestable();
      expect(current, findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      expect(
        tester.getCenter(find.text('Part 92')).dy,
        greaterThan(tester.getCenter(current).dy),
      );
      await tapVisible(tester, find.text('Part 92'));
      expect(picker.results, [_current - 1]);
    },
  );

  testWidgets(
    'reversed search opens the bookmarked duplicate by source ordinal',
    (tester) async {
      final picker = await _open(tester);
      await tester.enterText(find.byType(TextField), 'Echo');
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      final marked = find.ancestor(
        of: find.byIcon(Icons.bookmark_rounded),
        matching: find.byType(ListTile),
      );
      expect(
        find.descendant(of: marked, matching: find.text('173')),
        findsOneWidget,
      );
      await tapVisible(tester, marked);
      expect(picker.results, [172]);
    },
  );

  testWidgets(
    'a held tap cannot open the duplicate that replaced its row after reversal',
    (tester) async {
      final picker = await _open(tester);
      await tester.enterText(find.byType(TextField), 'Echo');
      await tester.pumpAndSettle();
      final touch = await tester.startGesture(tester.getCenter(find.text('1')));
      await tester.pump();
      await tester.tap(find.byTooltip(picker.labels.reverseChapterOrder));
      await tester.pump();
      expect(find.text('173').hitTestable(), findsOneWidget);
      await touch.up();
      await tester.pumpAndSettle();
      expect(picker.results, isEmpty);
      await tapVisible(tester, find.text('173'));
      expect(picker.results, [172]);
    },
  );
}
