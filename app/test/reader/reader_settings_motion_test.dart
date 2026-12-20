import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/reader_appearance_controls.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

Future<AppStrings> _open(
  WidgetTester tester,
  ReadingPreferences settings, {
  bool disabled = false,
  bool narrow = false,
  WidgetBuilder? navigation,
}) async {
  tester.view.physicalSize = narrow
      ? const Size(320, 700)
      : const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(narrow ? 'ar' : 'en'),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      theme: ReaderDesign.theme(settings.palette, Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disabled,
          textScaler: TextScaler.linear(narrow ? 1.6 : 1),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => sheet<void>(
              context,
              PreferencesSheet(settings: settings, navigation: navigation),
            ),
            child: Text(context.l10n.settings),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(TextButton));
  await tester.pumpAndSettle();
  return tester.element(find.byType(PreferencesSheet)).l10n;
}

void main() {
  testWidgets(
    'a normal tab change slides the panel, then a swipe changes tabs',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      var builds = 0;
      final labels = await _open(
        tester,
        settings,
        navigation: (_) {
          builds++;
          return const SizedBox.shrink();
        },
      );
      final heading = find.text(labels.translationSettingsTitle);
      await tester.tap(find.text(labels.general));
      await tester.pump();
      final before = builds;
      expect(before, greaterThan(0));
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 14));
      }
      // Only the transition should be ticking, not the outgoing reader form.
      expect(builds, before);
      final during = tester.getTopLeft(heading).dx;
      await tester.pumpAndSettle();
      expect(during, greaterThan(tester.getTopLeft(heading).dx));
      expect(during, lessThan(390));
      await tester.drag(heading, const Offset(-265, 0));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderAppearanceControls), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PreferencesSheet), findsNothing);
    },
  );

  testWidgets(
    'settings tabs have independent positions and keep the font search',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final labels = await _open(
        tester,
        settings,
        navigation: (_) => const SizedBox(height: 1200),
      );
      final vertical = find.descendant(
        of: find.byType(PreferencesSheet),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      double offset() =>
          tester.state<ScrollableState>(vertical.first).position.pixels;
      await tester.drag(find.text(labels.readerPresets), const Offset(0, -360));
      await tester.pumpAndSettle();
      final prior = offset();
      expect(prior, greaterThan(0));
      await tester.tap(find.text(labels.readerFonts));
      await tester.pumpAndSettle();
      expect(offset(), 0);
      await tester.enterText(find.byType(TextField), 'Rob');
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.reader));
      await tester.pumpAndSettle();
      expect(offset(), closeTo(prior, 0.5));
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(find.text(labels.readerFonts));
      await tester.pumpAndSettle();
      expect(find.text('Rob'), findsOneWidget);
    },
  );

  for (final option in ['saved', 'system', 'ink']) {
    testWidgets(
      '$option reduced motion settles immediately and prevents a page swipe',
      (tester) async {
        final settings = ReadingPreferences(null);
        addTearDown(settings.dispose);
        if (option == 'ink') await settings.update(palette: Palette.ink);
        if (option == 'saved') {
          await settings.saveReaderOptions(
            settings.readerOptions.copyWith(reducedMotion: true),
          );
        }
        final labels = await _open(
          tester,
          settings,
          disabled: option == 'system',
        );
        final button = find.text(labels.general);
        final surface = Theme.of(tester.element(button)).colorScheme.surface;
        await tester.tap(button);
        await tester.pump();
        final heading = find.text(labels.translationSettingsTitle);
        expect(heading.hitTestable(), findsOneWidget);
        final fills = find.descendant(
          of: find.byType(PreferencesSheet),
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).color == surface &&
                (w.decoration as BoxDecoration).borderRadius == Space.pill,
          ),
        );
        expect(
          fills.evaluate().any((element) {
            final box = element.renderObject! as RenderBox;
            return (box.localToGlobal(Offset.zero) & box.size).contains(
              tester.getCenter(button),
            );
          }),
          isTrue,
        );
        await tester.drag(heading, const Offset(-265, 0));
        await tester.pumpAndSettle();
        expect(heading.hitTestable(), findsOneWidget);
        expect(settings.readerOptions.reducedMotion, option == 'saved');
      },
    );
  }

  testWidgets('a live motion change keeps the tab and the latest tap wins', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final labels = await _open(tester, settings);
    await tester.tap(find.text(labels.general));
    await tester.pumpAndSettle();
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(reducedMotion: true),
    );
    await tester.pump();
    expect(
      find.text(labels.translationSettingsTitle).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text(labels.readerFonts));
    await tester.pump();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(reducedMotion: false),
    );
    await tester.pumpAndSettle();
    for (final name in [labels.reader, labels.general, labels.readerColors]) {
      await tester.tap(find.text(name));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
    }
    await tester.pumpAndSettle();
    expect(find.byType(ReaderAppearanceControls), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scaled Arabic uses two rows and swipes toward the next logical tab',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final labels = await _open(tester, settings, narrow: true);
      final first = tester.getCenter(find.text(labels.reader));
      final second = tester.getCenter(find.text(labels.general));
      final third = tester.getCenter(find.text(labels.readerColors));
      expect(first.dx, greaterThan(second.dx));
      expect(third.dy, greaterThan(first.dy));
      await tester.drag(find.text(labels.readerPresets), const Offset(235, 0));
      await tester.pumpAndSettle();
      expect(
        find.text(labels.translationSettingsTitle).hitTestable(),
        findsOneWidget,
      );
      final fonts = find.text(labels.readerFonts);
      Focus.of(tester.element(fonts)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
