import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';

Future<AppStrings> _open(
  WidgetTester tester,
  ReadingPreferences settings, {
  bool disabled = false,
  bool narrow = false,
  List<Widget> Function(BuildContext, ReadingPreferences)? navigation,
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

Finder _verticalList() => find
    .descendant(
      of: find.byType(PreferencesSheet),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    )
    .first;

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
        navigation: (_, _) {
          builds++;
          return const [SizedBox.shrink()];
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
      expect(find.text(labels.customBrightness), findsOneWidget);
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
        navigation: (_, _) => const [SizedBox(height: 1200)],
      );
      double offset() =>
          tester.state<ScrollableState>(_verticalList()).position.pixels;
      await tester.drag(find.text(labels.readerPresets), const Offset(0, -360));
      await tester.pumpAndSettle();
      final prior = offset();
      expect(prior, greaterThan(0));
      await tester.ensureVisible(find.text(labels.readerFonts));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.readerFonts));
      await tester.pumpAndSettle();
      expect(offset(), 0);
      await tester.enterText(find.byType(TextField), 'Rob');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(labels.reader));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.reader));
      await tester.pumpAndSettle();
      expect(offset(), closeTo(prior, 0.5));
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.ensureVisible(find.text(labels.readerFonts));
      await tester.pumpAndSettle();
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
        await tester.tap(button);
        await tester.pump();
        final heading = find.text(labels.translationSettingsTitle);
        expect(heading.hitTestable(), findsOneWidget);
        final controller = DefaultTabController.of(tester.element(button));
        expect(controller.index, 1);
        expect(controller.animation!.value, 1);
        expect(controller.animationDuration, Duration.zero);
        expect(controller.indexIsChanging, isFalse);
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
    await tester.ensureVisible(find.text(labels.readerFonts));
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.readerFonts));
    await tester.pump();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(reducedMotion: false),
    );
    await tester.pumpAndSettle();
    for (final name in [labels.reader, labels.general, labels.readerColors]) {
      await tester.ensureVisible(find.text(name));
      await tester.tap(find.text(name));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
    }
    await tester.pumpAndSettle();
    expect(find.text(labels.customBrightness), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scaled Arabic scrolls the tab strip and swipes to the next logical tab',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final labels = await _open(tester, settings, narrow: true);
      final first = tester.getCenter(find.text(labels.reader));
      final second = tester.getCenter(find.text(labels.general));
      final third = tester.getCenter(find.text(labels.readerColors));
      expect(first.dx, greaterThan(second.dx));
      expect(third.dy, first.dy);
      expect(third.dx, lessThan(second.dx));
      expect(tester.widget<TabBar>(find.byType(TabBar)).isScrollable, isTrue);
      await tester.drag(find.text(labels.readerPresets), const Offset(235, 0));
      await tester.pumpAndSettle();
      expect(
        find.text(labels.translationSettingsTitle).hitTestable(),
        findsOneWidget,
      );
      final fonts = find.text(labels.readerFonts);
      await tester.ensureVisible(fonts);
      await tester.pumpAndSettle();
      Focus.of(tester.element(fonts)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('margin previews stay local until each slider is released', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final labels = await _open(
      tester,
      settings,
      navigation: ReaderNavigationControls.sections,
    );
    await tester.scrollUntilVisible(
      find.text(labels.margins),
      180,
      scrollable: _verticalList(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.margins));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byIcon(Icons.swap_horiz_rounded),
      180,
      scrollable: _verticalList(),
    );
    await tester.pumpAndSettle();
    Slider margin(IconData axis) => tester.widget<Slider>(
      find.descendant(
        of: find.widgetWithIcon(Row, axis),
        matching: find.byType(Slider),
      ),
    );
    Slider side() => margin(Icons.swap_horiz_rounded);
    Slider vertical() => margin(Icons.swap_vert_rounded);
    final link = find.widgetWithText(
      SwitchListTile,
      labels.readerSeparateMargins,
    );
    final untouched = tester.widget(link);
    final otherAxis = vertical();
    side().onChanged!(31);
    await tester.pump();
    expect(side().value, 31);
    expect(
      side().semanticFormatterCallback!(31),
      labels.readerOptionSemantics(
        labels.readerHorizontalMargin,
        labels.formatNumber(31),
      ),
    );
    expect(settings.readerOptions.margin, isNull);
    final siblingStable = identical(vertical(), otherAxis);
    final switchStable = identical(tester.widget(link), untouched);
    vertical().onChanged!(43);
    await tester.pump();
    side().onChangeEnd!(31);
    await tester.pumpAndSettle();
    expect(settings.readerOptions.margin, 31);
    expect(settings.readerOptions.verticalMargin, isNull);
    expect(vertical().value, 43);
    vertical().onChangeEnd!(43);
    await tester.pumpAndSettle();
    expect(settings.readerOptions.verticalMargin, 43);
    expect(settings.readerOptions.margin, 31);
    expect(siblingStable, isTrue);
    expect(switchStable, isTrue);

    tester.widget<SwitchListTile>(link).onChanged!(true);
    await tester.pumpAndSettle();
    expect(settings.readerOptions.rightMargin, 31);
    expect(settings.readerOptions.bottomMargin, 43);
    for (final axis in [
      Icons.border_right_rounded,
      Icons.border_bottom_rounded,
    ]) {
      margin(axis).onChanged!(55);
    }
    await tester.pump();
    final right = margin(Icons.border_right_rounded);
    final bottom = margin(Icons.border_bottom_rounded);
    expect(right.value, 55);
    expect(bottom.value, 55);

    // Releases can arrive before the next frame removes the old sliders.
    tester.widget<SwitchListTile>(link).onChanged!(false);
    expect(settings.readerOptions.separateMargins, isFalse);
    right.onChangeEnd!(55);
    bottom.onChangeEnd!(55);
    await tester.pumpAndSettle();
    expect(settings.readerOptions.rightMargin, isNull);
    expect(settings.readerOptions.bottomMargin, isNull);
    expect(side().value, 31);
    expect(vertical().value, 43);
  });

  testWidgets('filtering fonts keeps the reader pager in place', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final labels = await _open(tester, settings, narrow: true);
    await tester.ensureVisible(find.text(labels.readerFonts));
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.readerFonts));
    await tester.pumpAndSettle();
    final pager = tester.widget(find.byType(TabBarView));
    final field = find.byType(TextField);
    for (final query in ['Rob', 'RoB', 'roma', 'Lo', '']) {
      await tester.enterText(field, query);
      await tester.pumpAndSettle();
      expect(
        find.text('Roboto'),
        query.isEmpty || query.startsWith('R') ? findsOneWidget : findsNothing,
      );
      expect(
        find.descendant(
          of: find.byWidgetPredicate((w) => w is ListTile && w.onTap != null),
          matching: find.text('Lora'),
        ),
        query.isEmpty || query == 'Lo' ? findsOneWidget : findsNothing,
      );
      expect(tester.testTextInput.isVisible, isTrue);
    }
    expect(tester.widget(find.byType(TabBarView)), same(pager));
    await tester.ensureVisible(find.text(labels.reader));
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.reader));
    await tester.pump(const Duration(milliseconds: 35));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PreferencesSheet), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a swipe back to Reader defers distant controls and restores scrolled choices',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final labels = await _open(
        tester,
        settings,
        navigation: ReaderNavigationControls.sections,
      );
      final transitions = find.widgetWithText(
        SwitchListTile,
        labels.pageTransitions,
        skipOffstage: false,
      );
      Future<void> returnToReader() async {
        await tester.tap(find.text(labels.general));
        await tester.pumpAndSettle();
        await tester.drag(
          find.text(labels.translationSettingsTitle),
          const Offset(265, 0),
        );
        await tester.pumpAndSettle();
      }

      await returnToReader();
      expect(find.text(labels.readerPresets).hitTestable(), findsOneWidget);
      expect(transitions, findsNothing);
      await tester.scrollUntilVisible(
        find.text(labels.navigationControls),
        180,
        scrollable: _verticalList(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.navigationControls));
      await tester.pumpAndSettle();
      final label = find.text(labels.pageTransitions);
      await tester.scrollUntilVisible(label, 180, scrollable: _verticalList());
      await tester.pumpAndSettle();
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.transitions, isFalse);
      await returnToReader();
      expect(label.hitTestable(), findsOneWidget);
      expect(tester.widget<SwitchListTile>(transitions).value, isFalse);
      await tester.drag(label, const Offset(-240, 0));
      await tester.pump(const Duration(milliseconds: 35));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PreferencesSheet), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reader sheet spaces top tabs evenly and collapses secondary sections until tapped or searched',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final labels = await _open(
        tester,
        settings,
        navigation: ReaderNavigationControls.sections,
      );
      final tabBar = tester.widget<TabBar>(find.byType(TabBar));
      expect(tabBar.isScrollable, isFalse);
      expect(tabBar.tabAlignment, TabAlignment.fill);

      // Everyday controls are visible immediately; fine-tuning starts collapsed.
      expect(find.byKey(const Key('reader-font-size')), findsOneWidget);
      expect(find.byKey(const Key('reader-font-weight')), findsNothing);
      expect(find.byKey(const Key('reader-autoscroll-speed')), findsNothing);

      // Tapping Typography expands its fine-tuning sliders.
      await tester.scrollUntilVisible(
        find.text(labels.typography),
        180,
        scrollable: _verticalList(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.typography));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-font-weight')), findsOneWidget);

      // Searching for a collapsed section auto-expands and reveals it.
      await tester.tap(find.byTooltip(labels.searchSettings));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(TextField),
        ),
        labels.optionsAutoScrollInterval,
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text(labels.autoScroll), findsOneWidget);
      expect(
        find.byKey(const Key('reader-autoscroll-interval')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
