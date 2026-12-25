import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final bright = l1 > l2 ? l1 : l2;
  final dark = l1 > l2 ? l2 : l1;
  return (bright + 0.05) / (dark + 0.05);
}

void main() {
  test('the original pairs preserve IDs and all palettes pass WCAG AA', () {
    expect(Palette.classics, hasLength(20));
    expect(Palette.reference, hasLength(40));
    expect(
      Palette.reference.map((p) => p.iReaderId),
      List.generate(40, (i) => -i - 1),
    );
    expect(Palette.classics.every((p) => p.iReaderId == null), isTrue);
    expect([
      ...Palette.classics,
      ...Palette.reference,
    ], unorderedEquals(Palette.values));
    for (final choice in Palette.reference) {
      for (final platform in Brightness.values) {
        expect(ReaderDesign.isDark(choice, platform), choice.iReaderId!.isEven);
      }
    }
    for (final brightness in Brightness.values) {
      for (final palette in Palette.values) {
        final scheme = ReaderDesign.theme(palette, brightness).colorScheme;
        expect(
          _contrastRatio(scheme.surface, scheme.onSurface),
          greaterThanOrEqualTo(4.5),
          reason: '$palette ($brightness) surface/onSurface contrast',
        );
        expect(
          _contrastRatio(scheme.surface, scheme.onSurfaceVariant),
          greaterThanOrEqualTo(4.5),
          reason: '$palette ($brightness) surface/onSurfaceVariant contrast',
        );
        expect(
          _contrastRatio(scheme.primary, scheme.onPrimary),
          greaterThanOrEqualTo(4.5),
          reason: '$palette ($brightness) primary/onPrimary contrast',
        );
        expect(
          _contrastRatio(scheme.primaryContainer, scheme.onPrimaryContainer),
          greaterThanOrEqualTo(4.5),
          reason:
              '$palette ($brightness) primaryContainer/onPrimaryContainer contrast',
        );
      }
    }
  });

  test('customSecondaryColor applies to ColorScheme, persists, exports/imports and rejects invalid values', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);

    await settings.update(
      palette: Palette.nord,
      customSecondaryColor: 0xFF006A6A,
    );
    expect(settings.customSecondaryColor, 0xFF006A6A);

    final theme = ReaderDesign.theme(
      settings.palette,
      Brightness.dark,
      customSecondary: Color(settings.customSecondaryColor!),
    );
    final base = ReaderDesign.theme(settings.palette, Brightness.dark);
    expect(theme.colorScheme.secondary, isNot(base.colorScheme.secondary));

    final reloaded = ReadingPreferences(store);
    expect(reloaded.palette, Palette.nord);
    expect(reloaded.customSecondaryColor, 0xFF006A6A);

    final exported = settings.exportThemeJson();
    final target = ReadingPreferences(null);
    expect(await target.importThemeJson(exported), isTrue);
    expect(target.palette, Palette.nord);
    expect(target.customSecondaryColor, 0xFF006A6A);

    expect(await settings.saveCurrentTheme('Nordic'), isTrue);
    final bundle = settings.exportAllThemesJson();
    final bundleTarget = ReadingPreferences(null);
    expect(await bundleTarget.importThemeJson(bundle), isTrue);
    expect(bundleTarget.savedThemes.single.customSecondaryColor, 0xFF006A6A);

    // Invalid secondary color is rejected atomically.
    final bad = jsonEncode({
      'v': 1,
      'palette': 'lavender',
      'customSecondaryColor': 'not-a-color',
    });
    expect(await settings.importThemeJson(bad), isFalse);
    expect(settings.palette, Palette.nord);
    expect(settings.customSecondaryColor, 0xFF006A6A);
  });

  testWidgets(
    'Appearance filters Light/Dark palettes, selects Nord and Secondary color cleanly',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => showAppearancePreferences(context, settings),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final themeFilter = find.byKey(const Key('appearance-theme-filter'));
      await tester.ensureVisible(themeFilter);
      await tester.pumpAndSettle();
      expect(find.text('Tachiyomi Light'), findsOneWidget);
      expect(find.text('Tachiyomi Dark'), findsOneWidget);
      expect(find.text('Golden Empire Light'), findsNothing);
      await tester.ensureVisible(find.text('Blue Light'));
      await tester.tap(find.text('Blue Light'));
      await tester.pumpAndSettle();
      expect(settings.palette, Palette.blueLight);
      await tester.ensureVisible(themeFilter);
      await tester.tap(
        find.descendant(of: themeFilter, matching: find.text('Dark')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tachiyomi Light'), findsNothing);
      expect(find.text('Tachiyomi Dark'), findsOneWidget);
      Future<void> revealClassic(String name, Brightness brightness) async {
        final rail = find.byKey(
          PageStorageKey(('theme-chips', false, brightness)),
        );
        await tester.ensureVisible(rail);
        await tester.scrollUntilVisible(
          find.text(name),
          160,
          scrollable: find.descendant(
            of: rail,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
      }

      await revealClassic('Catppuccin', Brightness.dark);
      expect(find.text('Catppuccin'), findsOneWidget);

      await tester.ensureVisible(find.text('Nord'));
      await tester.tap(find.text('Nord'));
      await tester.pumpAndSettle();
      expect(settings.palette, Palette.nord);

      await tester.ensureVisible(themeFilter);
      await tester.tap(
        find.descendant(of: themeFilter, matching: find.text('Light')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nord'), findsNothing);
      expect(find.text('Tachiyomi Dark'), findsNothing);
      await revealClassic('Yotsuba', Brightness.light);
      expect(find.text('Lavender'), findsOneWidget);
      expect(find.text('Yotsuba'), findsOneWidget);

      final secondarySection = find.byKey(
        const Key('appearance-secondary-color'),
      );
      await tester.scrollUntilVisible(
        secondarySection,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(secondarySection);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(of: secondarySection, matching: find.text('#006A6A')),
      );
      await tester.pumpAndSettle();
      expect(settings.customSecondaryColor, 0xFF006A6A);
    },
  );

  testWidgets(
    'Appearance theme filter and secondary color render cleanly on 320x680 Arabic RTL 2x',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => showAppearancePreferences(context, settings),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('appearance-secondary-color')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
