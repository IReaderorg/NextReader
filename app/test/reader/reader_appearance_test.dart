import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/reader_appearance_controls.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';

void main() {
  testWidgets(
    'one RTL paper row scrolls to the last labeled swatch at large text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.update(palette: Palette.ink);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (_, _) => ReaderAppearanceControls(settings: settings),
              ),
            ),
          ),
          language: 'ar',
          scale: 1.6,
        ),
      );
      await tester.pumpAndSettle();
      final first = find.byKey(const Key('reader-paper-0'));
      final second = find.byKey(const Key('reader-paper-1'));
      final last = find.byKey(const Key('reader-paper-13'));
      final labels = tester.element(first).l10n;
      final label = labels.readerPaperPair('#F8FD89', '#000000');
      expect(tester.getSize(first), const Size.square(60));
      expect(
        tester.getCenter(first).dx,
        greaterThan(tester.getCenter(second).dx),
      );
      final row = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.left,
      );
      expect(row, findsOneWidget);
      await tester.scrollUntilVisible(last, 180, scrollable: row);
      await tester.pumpAndSettle();
      expect(tester.getCenter(last).dy, closeTo(tester.getCenter(row).dy, 1));
      expect(find.byTooltip(label), findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.paper, 0xfff8fd89);
      expect(settings.readerOptions.ink, 0xff000000);
      expect(settings.palette, Palette.ink);
      expect(
        tester.getSemantics(last),
        isSemantics(
          tooltip: label,
          isSelected: true,
          isButton: true,
          isInMutuallyExclusiveGroup: true,
          hasTapAction: true,
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'keyboard traversal can reach and select an off-screen paper swatch',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: ReaderAppearanceControls(settings: settings),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const last = Key('reader-paper-13');
      bool focused() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<InkWell>()
              ?.key ==
          last;
      for (var i = 0; i < 24 && !focused(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(focused(), isTrue);
      expect(find.byKey(last).hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.paper, 0xfff8fd89);
    },
  );

  testWidgets('mouse dragging scrolls paper swatches horizontally on desktop', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: settings,
              builder: (_, _) => ReaderAppearanceControls(settings: settings),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strip = find.byKey(const PageStorageKey('reader-paper-choices'));
    // The lazy strip can discard its first swatch after the drag.
    final row = tester.widget<ListView>(strip);
    expect(row.scrollDirection, Axis.horizontal);
    final before = row.controller!.offset;
    await tester.drag(
      strip,
      const Offset(-220, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(row.controller!.offset, greaterThan(before + 100));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reader and listening settings share a controlled alignment row',
    (tester) async {
      const prior = ReaderOptions(scrollSpeed: 5, paper: 0xff123456);
      ReaderOptions? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderAlignmentControl(
              options: prior,
              onChanged: (next) => result = next,
            ),
          ),
        ),
      );
      expect(find.byType(IconButton), findsNWidgets(4));
      await tester.tap(find.byIcon(Icons.format_align_justify_rounded));
      await tester.pumpAndSettle();
      expect(result?.alignment, ProseAlignment.justify);
      expect(result?.scrollSpeed, 5);
      expect(result?.paper, prior.paper);
      expect(prior.alignment, ProseAlignment.left);
    },
  );
  testWidgets(
    'reader paper overrides stay local across restart, reset and RTL',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await tester.binding.setSurfaceSize(const Size(320, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: settings,
                    builder: (context, _) => Column(
                      children: [
                        ReaderPaper(
                          settings: settings,
                          child: const ChapterBody(text: 'A passage.'),
                        ),
                        ReaderAppearanceControls(settings: settings),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final prior = settings.palette;
      await tester.tap(find.byKey(const Key('reader-paper-0')));
      await tester.pumpAndSettle();
      expect(settings.palette, prior);
      expect(settings.readerOptions.paper, 0xff000000);
      expect(ReadingPreferences(store).readerOptions.ink, 0xffffffff);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).style!.color,
        Colors.white,
      );
      await tester.tap(find.byKey(const Key('reader-paper-reset')));
      await tester.pumpAndSettle();
      expect(ReadingPreferences(store).readerOptions.paper, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a shared color choice validates hex values, transparency and reset',
    (tester) async {
      final results = <Color?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderColorChoice(
              label: 'Highlight',
              value: Colors.red,
              fallback: Colors.blue,
              transparent: true,
              onChanged: results.add,
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('Highlight'));
        await tester.pumpAndSettle();
      }

      await open();
      await tester.enterText(find.byType(TextField), 'GG');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), '#89abcd');
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(results, [const Color(0xff89abcd)]);
      await open();
      await tester.tap(find.byKey(const Key('reader-color-transparent')));
      await tester.pumpAndSettle();
      expect(results.last, Colors.transparent);
      await open();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(results.last, isNull);
    },
  );
}
