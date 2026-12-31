import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/presentation/downloads_page.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/features/library/presentation/backup_page.dart';
import 'package:omnira/features/more/presentation/diagnostics_page.dart';
import 'package:omnira/features/platform/presentation/platform_controls.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/features/translation/presentation/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnira/features/preferences/presentation/library_display.dart';
import 'package:omnira/features/preferences/presentation/reader_controls.dart';
import 'package:omnira/features/preferences/settings_page.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../support/category_rules_fixture.dart';
import '../support/manual_downloads.dart';
import 'appearance_controls.dart';

Future<ReadingPreferences> openSettings(
  WidgetTester tester, {
  bool accessible = false,
}) async {
  final settings = ReadingPreferences(null);
  final library = PreviewLibrary(empty: true);
  final services = AppServices.create(
    categoryRules: CategoryRulesFixture(library),
  );
  addTearDown(services.dispose);
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: MaterialApp(
        builder: (context, child) => !accessible
            ? child!
            : Directionality(
                textDirection: TextDirection.rtl,
                child: MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(2)),
                  child: child!,
                ),
              ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showSettings(
                context,
                settings: settings,
                library: library,
                onChanged: () {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return settings;
}

Future<void> select(WidgetTester tester, String label) async {
  final item = find.text(label);
  if (item.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      item,
      190,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Settings shortcuts respect composition and dismiss one layer', (
    tester,
  ) async {
    await openSettings(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(field.autofillHints, isNull);
    final input = field.controller!;
    tester.testTextInput.enterText('theme');
    await tester.pumpAndSettle();

    input.value = input.value.copyWith(
      composing: const TextRange(start: 0, end: 5),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(input.value.composing, const TextRange(start: 0, end: 5));
    input.clearComposing();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(input.text, 'theme');
    expect(
      input.selection,
      const TextSelection(baseOffset: 0, extentOffset: 5),
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byTooltip('Search settings'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.pumpAndSettle();
    final reopened = tester.widget<TextField>(find.byType(TextField));
    expect(reopened.focusNode!.hasPrimaryFocus, isTrue);
    expect(reopened.controller!.text, isEmpty);
  });

  testWidgets(
    'manual downloads remain reachable without promising a Wi-Fi restriction',
    (tester) async {
      useManualDownloads(tester);
      await tester.pumpWidget(Omnira(library: PreviewLibrary()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More').last);
      await tester.pumpAndSettle();
      await select(tester, 'Settings');
      await select(tester, 'Library');

      await tester.scrollUntilVisible(
        find.text('Downloads can use mobile data'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Downloads can use mobile data'), findsOneWidget);
      expect(find.text('Background downloads on Wi-Fi only'), findsNothing);
      await select(tester, 'Downloads');
      expect(find.byType(DownloadsPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Settings and the reader share live appearance and typography preferences',
    (tester) async {
      final settings = await openSettings(tester);
      await select(tester, 'Appearance');
      expect(find.byKey(const Key('appearance-theme-filter')), findsOneWidget);
      await revealAppearance(tester, find.byType(PaletteChips));
      await select(tester, 'OLED');
      expect(settings.palette, Palette.oled);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await select(tester, 'General');
      await select(tester, 'App Language');
      await select(tester, 'English');
      expect(settings.languageTag, 'en');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await select(tester, 'Reader');
      expect(find.byType(ReaderTypeControls), findsOneWidget);
      await select(tester, 'Serif typeface');
      expect(settings.serif, isFalse);
      await select(tester, 'Show Page Number');
      await select(tester, 'Show Current Time');
      await select(tester, 'Keep Screen On');
      expect(settings.showPageNumber, isFalse);
      expect(settings.showCurrentTime, isTrue);
      expect(settings.keepScreenOn, isTrue);
    },
  );

  testWidgets('Translation and backup open their live management pages', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await openSettings(tester);
    await select(tester, 'Translation');
    expect(find.byType(TranslationSettingsPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await select(tester, 'Backup and restore');
    expect(find.byType(SyncAndBackupPage), findsOneWidget);
    expect(find.byType(BackupPage), findsOneWidget);
  });

  testWidgets(
    'Library changes apply directly, independent of filter and sort',
    (tester) async {
      useManualDownloads(tester);
      final settings = await openSettings(tester);
      await select(tester, 'Library');
      expect(find.byType(LibraryDisplayControls), findsOneWidget);
      await select(tester, 'List Layout');
      expect(settings.layout, ShelfLayout.list);
      await select(tester, 'Compact Layout');
      final slider = tester.widget<Slider>(find.byType(Slider));
      final orientation = MediaQuery.orientationOf(
        tester.element(find.byType(Slider)),
      );
      final before = settings.columnsFor(orientation);
      slider.onChanged!(6);
      await tester.pump();
      expect(settings.columnsFor(orientation), before);
      slider.onChangeEnd!(6);
      await tester.pumpAndSettle();
      expect(settings.columnsFor(orientation), 6);
      await select(tester, 'Categories');
      expect(find.byTooltip('Create category'), findsOneWidget);
    },
  );

  testWidgets(
    'Reading time and incognito switches are independent at 200% in RTL',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = await openSettings(tester, accessible: true);
      await select(tester, 'Security & Privacy');
      await select(tester, 'Reading Statistics');
      expect(settings.trackReading, isFalse);
      expect(settings.incognito, isFalse);
      await select(tester, 'Incognito mode');
      expect(settings.trackReading, isFalse);
      expect(settings.incognito, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'merged General, Library, and Diagnostics screens host their folded sections inline',
    (tester) async {
      useManualDownloads(tester);
      final settings = await openSettings(tester);

      await select(tester, 'General');
      await tester.scrollUntilVisible(
        find.text('Max performance mode'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Max performance mode'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Leaderboard'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Leaderboard'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await select(tester, 'Library');
      await tester.scrollUntilVisible(
        find.text('Similar titles (experimental)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Similar titles (experimental)'), findsOneWidget);
      expect(find.text('Show similar titles'), findsOneWidget);
      expect(settings.similarTitles.enabled, isFalse);
      await select(tester, 'Show similar titles');
      expect(settings.similarTitles.enabled, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: DiagnosticsPage(library: PreviewLibrary(empty: true)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byType(DeepLinkTesterSection),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(DeepLinkTesterSection), findsOneWidget);
    },
  );
}
