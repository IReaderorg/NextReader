import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/preference_pages.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('ReaderDesign.theme applies True Black only on dark non-ink themes and seeds customPrimary', () {
    final normalDark = ReaderDesign.theme(Palette.night, Brightness.dark);
    final amoledDark = ReaderDesign.theme(
      Palette.night,
      Brightness.dark,
      trueBlack: true,
    );
    expect(normalDark.scaffoldBackgroundColor, isNot(Colors.black));
    expect(amoledDark.scaffoldBackgroundColor, Colors.black);
    expect(amoledDark.colorScheme.surface, Colors.black);
    expect(amoledDark.appBarTheme.backgroundColor, Colors.black);

    final lightWithFlag = ReaderDesign.theme(
      Palette.gold,
      Brightness.light,
      trueBlack: true,
    );
    expect(lightWithFlag.scaffoldBackgroundColor, isNot(Colors.black));

    final inkWithFlag = ReaderDesign.theme(
      Palette.ink,
      Brightness.light,
      trueBlack: true,
      customPrimary: const Color(0xFF006A6A),
    );
    expect(inkWithFlag.colorScheme.primary, Colors.black);

    final defaultGold = ReaderDesign.theme(Palette.gold, Brightness.light);
    final seededGold = ReaderDesign.theme(
      Palette.gold,
      Brightness.light,
      customPrimary: const Color(0xFF6750A4),
    );
    expect(
      seededGold.colorScheme.primary,
      isNot(defaultGold.colorScheme.primary),
    );
  });

  test('Theme JSON export/import round-trips valid data and rejects malformed payloads without mutating state', () async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    addTearDown(settings.dispose);

    await settings.update(
      palette: Palette.midnight,
      trueBlackMode: true,
      customPrimaryColor: 0x123456,
    );
    await settings.saveReaderOptions(
      const ReaderOptions(paper: 0xFF101014, ink: 0xFFECECEC),
    );
    final exported = settings.exportThemeJson();

    final restored = ReadingPreferences(await SharedPreferences.getInstance());
    addTearDown(restored.dispose);
    expect(restored.trueBlackMode, isTrue);
    expect(restored.customPrimaryColor, 0xFF123456);

    final target = ReadingPreferences(null);
    addTearDown(target.dispose);
    await target.update(palette: Palette.sepia, trueBlackMode: false);

    expect(await target.importThemeJson('not json'), isFalse);
    expect(await target.importThemeJson('{"v":2,"palette":"night"}'), isFalse);
    expect(
      await target.importThemeJson('{"v":1,"palette":"nonexistent"}'),
      isFalse,
    );
    expect(
      await target.importThemeJson(
        '{"v":1,"palette":"night","customPrimaryColor":-1}',
      ),
      isFalse,
    );
    expect(target.palette, Palette.sepia);
    expect(target.trueBlackMode, isFalse);

    expect(await target.importThemeJson(exported), isTrue);
    expect(target.palette, Palette.midnight);
    expect(target.trueBlackMode, isTrue);
    expect(target.customPrimaryColor, 0xFF123456);
    expect(target.readerOptions.paper, 0xFF101014);
    expect(target.readerOptions.ink, 0xFFECECEC);
  });

  testWidgets(
    'Appearance page toggles True Black, validates custom hex, exports and rejects bad import JSON',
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
      addTearDown(settings.dispose);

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

      await tester.tap(find.text('Use True Black (AMOLED)'));
      await tester.pumpAndSettle();
      expect(settings.trueBlackMode, isTrue);

      await tester.scrollUntilVisible(
        find.text('Custom hex'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Custom hex').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Custom hex').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'xyz');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid 6-digit hex color (e.g. #0057CE).'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), '#006A6A');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(settings.customPrimaryColor, 0xFF006A6A);

      await tester.scrollUntilVisible(find.text('Export theme'), 200);
      await tester.tap(find.text('Export theme'));
      await tester.pumpAndSettle();
      expect(copied, contains('"trueBlackMode": true'));
      expect(find.text('Theme JSON copied to clipboard.'), findsOneWidget);

      await tester.tap(find.text('Import theme'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '{bad}');
      await tester.tap(find.widgetWithText(FilledButton, 'Import theme'));
      await tester.pumpAndSettle();
      expect(
        find.text('Invalid theme JSON. Your current theme was not changed.'),
        findsOneWidget,
      );
      expect(settings.customPrimaryColor, 0xFF006A6A);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      final primaryDefault = find.descendant(
        of: find.byKey(const Key('appearance-primary-color')),
        matching: find.text('Default'),
      );
      await tester.scrollUntilVisible(primaryDefault, -200);
      await tester.ensureVisible(primaryDefault);
      await tester.pumpAndSettle();
      await tester.tap(primaryDefault);
      await tester.pumpAndSettle();
      expect(settings.customPrimaryColor, isNull);
    },
  );

  testWidgets('Appearance page renders overflow-free in 320dp Arabic RTL 2x', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final settings = ReadingPreferences(null);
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

    final ar = tester.element(find.byType(ListView)).l10n;
    await tester.scrollUntilVisible(find.text(ar.optionsExportTheme), 200);
    await tester.pumpAndSettle();
    expect(find.text(ar.optionsImportTheme), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
