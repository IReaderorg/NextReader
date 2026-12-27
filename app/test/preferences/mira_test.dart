import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/mira.dart';
import 'package:nextreader/features/preferences/settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'companion and journey switches are local, independent and reversible',
    () async {
      SharedPreferences.setMockInitialValues({
        'miraAccessory.v1': '../invalid',
      });
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      expect(settings.miraAccessory, 'none');
      await settings.update(showMira: false, miraAccessory: 'scarf');
      await settings.update(showReadingJourney: false);
      await expectLater(
        settings.update(showMira: true, miraAccessory: 'invalid'),
        throwsFormatException,
      );
      final reopened = ReadingPreferences(store);
      addTearDown(reopened.dispose);
      expect(reopened.showMira, isFalse);
      expect(reopened.miraAccessory, 'scarf');
      expect(reopened.trackReading, isTrue);
      expect(reopened.showReadingJourney, isFalse);
      await reopened.update(showMira: true);
      expect(reopened.showReadingJourney, isFalse);
      expect(reopened.miraAccessory, 'scarf');
    },
  );

  testWidgets('art follows animation limits, size and the master switch', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    Future<void> display({bool reduce = false, bool active = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingScope(
            preferences: settings,
            child: MediaQuery(
              data: MediaQueryData(
                devicePixelRatio: 4,
                disableAnimations: reduce,
              ),
              child: TickerMode(
                enabled: active,
                child: const Center(child: Mira(pose: MiraPose.celebrating)),
              ),
            ),
          ),
        ),
      );
    }

    ResizeImage image() =>
        tester.widget<Image>(find.byType(Image)).image as ResizeImage;
    String file() => (image().imageProvider as AssetImage).assetName;
    await display();
    expect(file(), 'assets/mira/burst.webp');
    expect(image().width, 304);
    await display(reduce: true);
    expect(file(), 'assets/mira/celebrating.webp');
    await display(active: false);
    expect(file(), 'assets/mira/celebrating.webp');
    await settings.update(maxPerformanceMode: true);
    await display();
    expect(file(), 'assets/mira/celebrating.webp');
    await settings.update(showMira: false);
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(tester.getSize(find.byType(Mira)), Size.zero);
  });

  testWidgets(
    'wide settings pair destinations and keep the localized Mira switch searchable',
    (tester) async {
      final settings = ReadingPreferences(null);
      final library = PreviewLibrary(empty: true);
      addTearDown(settings.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1220, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: SettingsPage(
              settings: settings,
              library: library,
              onChanged: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(SettingsPage)).l10n;
      final a = find.byKey(ValueKey(s.general));
      final b = find.byKey(ValueKey(s.appearance));
      expect(tester.getCenter(b).dx, greaterThan(tester.getCenter(a).dx));
      tester.view.physicalSize = const Size(340, 780);
      await tester.pumpAndSettle();
      expect(tester.getCenter(b).dy, greaterThan(tester.getCenter(a).dy));
      await tester.tap(find.byTooltip(s.searchSettings));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Mira');
      await tester.pumpAndSettle();
      expect(s.optionsShowMira, 'Mostrar a Mira');
      expect(
        find.descendant(
          of: find.byKey(ValueKey(s.optionsPerformance)),
          matching: find.text(s.optionsShowMira),
        ),
        findsOneWidget,
      );
      final performance = find.text(s.optionsPerformance);
      await tester.ensureVisible(performance);
      await tester.tap(performance);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, s.optionsPerformance), findsOneWidget);
      final mira = find.widgetWithText(SwitchListTile, s.optionsShowMira);
      await tester.scrollUntilVisible(
        mira,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(mira.hitTestable(), findsOneWidget);
      expect(tester.widget<SwitchListTile>(mira).value, isTrue);
      await tester.tap(find.text(s.optionsShowMira));
      await tester.pumpAndSettle();
      expect(settings.showMira, isFalse);
      expect(tester.widget<SwitchListTile>(mira).value, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
