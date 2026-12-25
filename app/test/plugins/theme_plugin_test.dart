import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/plugins/plugin_scope.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../preferences/appearance_controls.dart';

const _key = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  test(
    'saved themes keep an optional identity and a built-in fallback',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store, restoreFont: false);
      await settings.update(palette: Palette.ink);
      await settings.update(pluginThemeKey: _key);
      expect(settings.palette, Palette.system);
      expect(settings.reduceMotion, isFalse);
      await settings.update(trueBlackMode: true);
      expect(
        ReadingPreferences(store, restoreFont: false).pluginThemeKey,
        _key,
      );
      expect(await settings.saveCurrentTheme('Ocean'), isTrue);
      final json = settings.exportThemeJson();
      expect((jsonDecode(json) as Map<String, Object?>)['palette'], 'system');
      final other = ReadingPreferences(null);
      expect(await other.importThemeJson(json), isTrue);
      expect(other.pluginThemeKey, _key);
      expect(
        await other.importThemeJson(settings.exportAllThemesJson()),
        isTrue,
      );
      await other.update(palette: Palette.nord);
      expect(other.pluginThemeKey, isNull);
      await other.applySavedTheme(other.savedThemes.single);
      expect(other.pluginThemeKey, _key);
      expect(other.trueBlackMode, isTrue);
      expect(
        await other.importThemeJson(json.replaceFirst(_key, 'invalid')),
        isFalse,
      );
      expect(other.pluginThemeKey, _key);
      await settings.update(palette: Palette.system);
      expect(
        ReadingPreferences(store, restoreFont: false).pluginThemeKey,
        isNull,
      );
    },
  );

  test('plugin colors preserve roles, custom overrides and true black', () {
    for (final brightness in Brightness.values) {
      final scheme = ReaderDesign.pluginColors(
        ColorScheme.fromSeed(
          brightness: brightness,
          seedColor: const Color(0xff126994),
          primary: Colors.black,
          onPrimary: Colors.black,
          tertiary: const Color(0xff036351),
          outline: const Color(0xff1872bd),
        ),
      );
      final theme = ReaderDesign.theme(
        Palette.system,
        brightness,
        pluginScheme: scheme,
      );
      expect(theme.brightness, brightness);
      expect(theme.colorScheme.primary, scheme.primary);
      expect(theme.colorScheme.onPrimary, Colors.white);
      expect(theme.colorScheme.tertiary, scheme.tertiary);
      expect(theme.colorScheme.outline, scheme.outline);
      expect(theme.colorScheme.inversePrimary, scheme.inversePrimary);
      expect(theme.scaffoldBackgroundColor, scheme.surfaceContainerLowest);
      final custom = ReaderDesign.theme(
        Palette.system,
        brightness,
        pluginScheme: scheme,
        trueBlack: true,
        customPrimary: const Color(0xffc04024),
        customSecondary: const Color(0xff138a21),
        customToolbar: const Color(0xff17302f),
      );
      expect(custom.colorScheme.primary, isNot(scheme.primary));
      expect(custom.colorScheme.secondary, isNot(scheme.secondary));
      expect(custom.appBarTheme.backgroundColor, const Color(0xff17302f));
      if (brightness == Brightness.dark) {
        expect(custom.scaffoldBackgroundColor, Colors.black);
        expect(custom.colorScheme.surface, Colors.black);
      }
    }
  });

  testWidgets(
    'Appearance reflects enabled themes and falls back without installing',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const ocean = InstalledPlugin(
        id: 'test.ocean',
        name: 'Ocean',
        description: '',
        author: 'Fixture',
        version: 1,
        selectionKey: _key,
        light: ColorScheme.light(),
        dark: ColorScheme.dark(),
      );
      final settings = ReadingPreferences(null);
      final enabled = ValueNotifier<List<InstalledPlugin>>(const [ocean]);
      addTearDown(enabled.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<List<InstalledPlugin>>(
          valueListenable: enabled,
          builder: (_, plugins, child) =>
              PluginScope(enabled: plugins, child: child!),
          child: MaterialApp(
            locale: const Locale('fa'),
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
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final plugin = find.byKey(const ValueKey(_key));
      final fallback = find.byKey(const ValueKey(Palette.system));
      await revealAppearance(tester, plugin);
      expect(settings.pluginThemeKey, isNull);
      await tester.tap(plugin);
      await tester.pumpAndSettle();
      expect(settings.pluginThemeKey, _key);
      expect(tester.widget<ChoiceChip>(plugin).selected, isTrue);
      expect(tester.widget<ChoiceChip>(fallback).selected, isFalse);
      enabled.value = const [];
      await tester.pumpAndSettle();
      expect(plugin, findsNothing);
      expect(tester.widget<ChoiceChip>(fallback).selected, isTrue);
      enabled.value = const [ocean];
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(plugin).selected, isTrue);
      await revealAppearance(tester, fallback);
      await tester.tap(fallback);
      await tester.pumpAndSettle();
      expect(settings.pluginThemeKey, isNull);
      expect(tester.widget<ChoiceChip>(fallback).selected, isTrue);
    },
  );
}
