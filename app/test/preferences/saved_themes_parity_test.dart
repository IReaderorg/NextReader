import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/presentation/storage_cleanup_page.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'appearance_controls.dart';

void main() {
  test('Saved themes persist, apply, delete, back up and reject invalid bundles atomically', () async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    addTearDown(settings.dispose);

    expect(settings.savedThemes, isEmpty);
    expect(await settings.saveCurrentTheme('   '), isFalse);

    await settings.update(palette: Palette.gold, customPrimaryColor: 0xC8941E);
    expect(await settings.saveCurrentTheme('Warm Dusk'), isTrue);
    expect(settings.savedThemes.length, 1);

    await settings.update(
      palette: Palette.midnight,
      trueBlackMode: true,
      clearCustomPrimary: true,
    );
    expect(await settings.saveCurrentTheme('OLED Night'), isTrue);
    final bundle = settings.exportAllThemesJson();

    final reopened = ReadingPreferences(await SharedPreferences.getInstance());
    addTearDown(reopened.dispose);
    expect(reopened.savedThemes.length, 2);

    expect(await reopened.importThemeJson('{"v":1,"themes":[]}'), isFalse);
    expect(
      await reopened.importThemeJson(
        '{"v":1,"themes":[{"name":"Good","palette":"gold"},{"name":"","palette":"night"}]}',
      ),
      isFalse,
    );
    expect(reopened.savedThemes.length, 2);

    // A valid bundle can overflow only after merging with existing names.
    final beforeImport = reopened.exportAllThemesJson();
    final tooMany = jsonEncode({
      'v': 1,
      'themes': [
        for (var i = 0; i < 23; i++)
          {...reopened.savedThemes.first.toJson(), 'name': 'Preset $i'},
      ],
    });
    expect(await reopened.importThemeJson(tooMany), isFalse);
    expect(reopened.exportAllThemesJson(), beforeImport);
    await store.reload();
    final persisted = ReadingPreferences(store, restoreFont: false);
    addTearDown(persisted.dispose);
    expect(persisted.exportAllThemesJson(), beforeImport);

    await reopened.deleteSavedTheme('Warm Dusk');
    expect(reopened.savedThemes.length, 1);

    expect(await reopened.importThemeJson(bundle), isTrue);
    expect(reopened.savedThemes.length, 2);

    await reopened.applySavedTheme(
      reopened.savedThemes.firstWhere((t) => t.name == 'Warm Dusk'),
    );
    expect(reopened.palette, Palette.gold);
    expect(reopened.customPrimaryColor, 0xFFC8941E);

    await reopened.clearSavedThemes();
    expect(reopened.savedThemes, isEmpty);
  });

  testWidgets(
    'Appearance saves/backs up/applies/deletes themes and Storage Cleanup resets them',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      final library = PreviewLibrary(empty: true);
      final service = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(settings.dispose);
      addTearDown(service.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showAppearancePreferences(context, settings),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await revealAppearance(tester, find.text('Save theme'));
      await tester.tap(find.text('Save theme'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Warm Dusk');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Warm Dusk'), findsOneWidget);

      await revealAppearance(tester, find.text('Backup all'));
      await tester.tap(find.text('Backup all'));
      await tester.pumpAndSettle();
      expect(copied, contains('"Warm Dusk"'));
      expect(
        find.text('Saved themes bundle copied to clipboard.'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            key: const ValueKey('cleanup'),
            home: StorageCleanupPage(service: service),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Reset custom themes'), 200);
      await tester.ensureVisible(find.text('Reset custom themes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset custom themes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(settings.savedThemes.length, 1);

      await tester.tap(find.text('Reset custom themes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(settings.savedThemes, isEmpty);
      expect(find.text('Custom themes cleared.'), findsOneWidget);
    },
  );

  testWidgets('Saved themes UI fits 320dp Arabic RTL 2x without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final settings = ReadingPreferences(null);
    await settings.saveCurrentTheme('غروب');
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2.0)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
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

    final ar = tester.element(appearanceList).l10n;
    await revealAppearance(tester, find.text(ar.optionsBackupAllThemes));
    expect(find.text('غروب'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
