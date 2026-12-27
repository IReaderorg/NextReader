import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/domain/bilingual.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_controls.dart';

ReaderPreset _preset(ReaderPresetId id) =>
    ReaderPreset.all.singleWhere((value) => value.id == id);

void main() {
  test(
    'phone and tablet typography presets retain reference values on reopen',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      for (final (tablet, choices) in [
        (false, ReaderPreset.all),
        (true, ReaderPreset.tablet),
      ]) {
        final settings = ReadingPreferences(store, tablet: tablet);
        addTearDown(settings.dispose);
        for (final preset in choices.take(6)) {
          await settings.applyPreset(preset);
          final loaded = ReadingPreferences(store, tablet: tablet);
          expect(loaded.matchesPreset(preset), isTrue);
          expect(loaded.readerOptions.paragraphIndent, preset.indent);
          expect(loaded.paragraphSpace, preset.paragraphGap);
          expect(loaded.prose.fontWeight, FontWeight(preset.weight!));
          expect(loaded.prose.letterSpacing, preset.letterSpacing! / 4);
          loaded.dispose();
        }
        final comfy = choices[1];
        expect(comfy.fontSize, tablet ? 24 : 22);
        expect(comfy.fontSize * comfy.lineHeight, closeTo(30, .001));
        expect(comfy.fontName, 'Open Sans');
      }
    },
  );

  test('large synced type values stay readable and do not lose their absolute line height', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    await settings.update(size: 26, leading: 58 / 26);
    final loaded = ReadingPreferences(store);
    expect(loaded.prose.fontSize, 26);
    expect(loaded.prose.height, 58 / 26);
    await loaded.update(size: 180, leading: .1);
    expect(loaded.prose.height, 1);
    expect(loaded.size, 180);
    settings.dispose();
    loaded.dispose();
  });

  test('special presets restore colors without changing motion', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    const original = ReaderOptions(
      paper: 0xffdcff00,
      ink: 0xffaa1166,
      weight: 600,
      verticalMargin: 17,
      paragraphGap: 13,
      transitions: false,
      selectable: true,
    );
    for (final (id, palette) in [
      (ReaderPresetId.eInk, Palette.ink),
      (ReaderPresetId.nightFocus, Palette.oled),
    ]) {
      await settings.saveReaderOptions(original);
      await settings.applyPreset(_preset(id));
      final opened = ReadingPreferences(store);
      expect(opened.palette, palette);
      final options = opened.readerOptions;
      expect((options.ink, options.paper), (null, null));
      expect(options.reducedMotion, isFalse);
      expect(options.transitions, isFalse);
      expect(options.selectable, isTrue);
      expect(options.verticalMargin, 17);
      expect(options.weight, 600);
      expect(options.paragraphGap, 13);
      await opened.applyPreset(_preset(ReaderPresetId.standard));
      final restored = ReadingPreferences(store);
      expect(restored.palette, Palette.system);
      expect(restored.readerOptions.reducedMotion, isFalse);
      expect(restored.readerOptions.transitions, isFalse);
    }

    // Existing accessibility choices, including pre-upgrade values, stay set.
    await settings.saveReaderOptions(original.copyWith(reducedMotion: true));
    await settings.applyPreset(_preset(ReaderPresetId.eInk));
    await settings.applyPreset(_preset(ReaderPresetId.compact));
    expect(ReadingPreferences(store).readerOptions.reducedMotion, isTrue);

    // Ordinary presets do not replace the reader's chosen paper or theme.
    await settings.update(palette: Palette.sepia);
    await settings.saveReaderOptions(original);
    await settings.applyPreset(_preset(ReaderPresetId.comfortable));
    final ordinary = ReadingPreferences(store);
    expect(ordinary.palette, Palette.sepia);
    expect(ordinary.readerOptions.paper, original.paper);
    expect(ordinary.readerOptions.ink, original.ink);
  });

  testWidgets('a preset check follows the displayed type, margins and ink', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store, tablet: true);
    addTearDown(settings.dispose);
    await tester.binding.setSurfaceSize(const Size(1240, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PreferencesSheet(settings: settings)),
      ),
    );
    await tester.pumpAndSettle();

    Finder card(String id) => find.byKey(Key('reader-preset-$id'));
    Finder tick(String id) => find.descendant(
      of: card(id),
      matching: find.byIcon(Icons.check_rounded),
    );

    expect(tick('standard'), findsOneWidget);
    await settings.update(serif: false);
    await tester.pumpAndSettle();
    expect(tick('standard'), findsNothing);
    await settings.update(serif: true);
    await settings.saveReaderOptions(const ReaderOptions(margin: 28));
    await tester.pumpAndSettle();
    expect(tick('standard'), findsNothing);
    await settings.saveReaderOptions(const ReaderOptions());
    await settings.update(leading: 1.575, palette: Palette.oled);
    await tester.pumpAndSettle();
    expect(tick('standard'), findsNothing);
    expect(tick('nightFocus'), findsNothing);
    await showReaderPreset(tester, 'nightFocus');
    await tester.pumpAndSettle();
    await tester.tap(card('nightFocus'));
    await tester.pumpAndSettle();
    expect(tick('nightFocus'), findsOneWidget);
    expect(tick('standard'), findsNothing);
    await tester.tap(card('eInk'));
    await tester.pumpAndSettle();
    expect(tick('eInk'), findsOneWidget);
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(ink: 0xff006633),
    );
    await tester.pumpAndSettle();
    expect(tick('eInk'), findsNothing);
    await showReaderPreset(tester, 'standard', reverse: true);
    await tester.tap(card('standard'));
    await tester.pumpAndSettle();
    expect(settings.palette, Palette.system);
    expect(tick('standard'), findsOneWidget);
    expect(settings.readerOptions.rightMargin, isNull);

    final margin = settings.sideMargin.round();
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(
        rightMargin: margin,
        verticalMargin: 17,
        bottomMargin: 23,
      ),
    );
    await tester.pumpAndSettle();
    expect(tick('standard'), findsOneWidget);
    await settings.saveReaderOptions(
      settings.readerOptions.copyWith(rightMargin: margin + 1),
    );
    await tester.pumpAndSettle();
    expect(tick('standard'), findsNothing);

    final reopened = ReadingPreferences(store, tablet: true);
    addTearDown(reopened.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: PreferencesSheet(settings: reopened)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reopened.readerOptions.rightMargin, margin + 1);
    expect(tick('standard'), findsNothing);
    await tester.tap(card('standard'));
    await tester.pumpAndSettle();
    expect(tick('standard'), findsOneWidget);
    final saved = ReadingPreferences(store, tablet: true);
    addTearDown(saved.dispose);
    expect(saved.readerOptions.margin, margin);
    expect(saved.readerOptions.rightMargin, margin);
    expect(saved.readerOptions.verticalMargin, 17);
    expect(saved.readerOptions.bottomMargin, 23);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RTL navigation reflects effective motion and saved choices', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final settings = ReadingPreferences(null);
    Future<void> mount({bool disabled = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                disableAnimations: disabled,
                textScaler: const TextScaler.linear(1.3),
                size: const Size(320, 740),
              ),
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
      await tester.pumpAndSettle();
    }

    await mount();
    final context = tester.element(find.byType(ReaderNavigationControls));
    expect(Directionality.of(context), TextDirection.rtl);
    final strings = context.l10n;
    SwitchListTile option(String name) => tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, name),
    );
    void checkDisabled() {
      expect(option(strings.reducedAnimations).value, isTrue);
      expect(option(strings.reducedAnimations).onChanged, isNull);
      expect(option(strings.pageTransitions).value, isFalse);
      expect(option(strings.pageTransitions).onChanged, isNull);
      expect(settings.readerOptions.reducedMotion, isFalse);
      expect(settings.readerOptions.transitions, isTrue);
    }

    expect(option(strings.pageTransitions).value, isTrue);
    await settings.applyPreset(_preset(ReaderPresetId.eInk));
    await tester.pumpAndSettle();
    checkDisabled();
    expect(
      find.text(
        'يحدّ الحبر الإلكتروني من الحركة. يبقى إعدادك المعتاد محفوظًا.',
      ),
      findsOneWidget,
    );
    await settings.applyPreset(_preset(ReaderPresetId.standard));
    await tester.pumpAndSettle();
    expect(option(strings.pageTransitions).value, isTrue);
    await mount(disabled: true);
    checkDisabled();
    expect(
      find.text('يحدّ جهازك من الحركة. يبقى إعدادك المعتاد محفوظًا.'),
      findsOneWidget,
    );
    await mount();
    expect(option(strings.reducedAnimations).onChanged, isNotNull);
    final reduced = find.text(strings.reducedAnimations);
    await tester.ensureVisible(reduced);
    await tester.pumpAndSettle();
    await tester.tap(reduced);
    await tester.pumpAndSettle();
    expect(settings.readerOptions.reducedMotion, isTrue);
    expect(option(strings.pageTransitions).value, isFalse);
    expect(option(strings.pageTransitions).onChanged, isNull);
    expect(settings.readerOptions.transitions, isTrue);
    await tester.tap(reduced);
    await tester.pumpAndSettle();
    expect(option(strings.pageTransitions).value, isTrue);
    expect(option(strings.pageTransitions).onChanged, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
