import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/features/reader/presentation/reader_scrollbar.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'ReaderOptions persists and clamps scrollbarWidth and scrollbarPadding',
    () {
      const defaults = ReaderOptions();
      expect(defaults.scrollbarWidth, 2);
      expect(defaults.scrollbarPadding, 4);

      final updated = defaults.copyWith(
        scrollbarWidth: 8,
        scrollbarPadding: 10,
      );
      final restored = ReaderOptions.restore(updated.encode());
      expect(restored.scrollbarWidth, 8);
      expect(restored.scrollbarPadding, 10);

      final clamped = defaults.copyWith(
        scrollbarWidth: 99,
        scrollbarPadding: -5,
      );
      expect(clamped.scrollbarWidth, 12);
      expect(clamped.scrollbarPadding, 0);
    },
  );

  testWidgets(
    'ReaderScrollbar applies configured width and padding from ReaderNavigationControls',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      final controller = ScrollController();
      addTearDown(settings.dispose);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: settings,
              builder: (_, _) => Column(
                children: [
                  SizedBox(
                    height: 120,
                    child: ReaderScrollbar(
                      controller: controller,
                      options: settings.readerOptions,
                      child: ListView.builder(
                        controller: controller,
                        itemCount: 20,
                        itemBuilder: (_, i) => Text('Row $i'),
                      ),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: ReaderNavigationControls(settings: settings),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final widthSlider = tester.widget<Slider>(
        find.byKey(const Key('reader-scrollbar-width')),
      );
      widthSlider.onChangeEnd!(6);
      await tester.pumpAndSettle();

      final paddingSlider = tester.widget<Slider>(
        find.byKey(const Key('reader-scrollbar-padding')),
      );
      paddingSlider.onChangeEnd!(12);
      await tester.pumpAndSettle();

      final bar = tester.widget<RawScrollbar>(find.byType(RawScrollbar));
      expect(bar.thickness, 6.0);
      expect(bar.crossAxisMargin, 12.0);
    },
  );

  testWidgets('Scrollbar controls fit 320dp Arabic RTL 2x without overflow', (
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
        home: Scaffold(
          body: ListenableBuilder(
            listenable: settings,
            builder: (_, _) => SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ReaderNavigationControls(settings: settings),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-scrollbar-width')), findsOneWidget);
    expect(find.byKey(const Key('reader-scrollbar-padding')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
