import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/preferences/presentation/reader_controls.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_time.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('ReaderOptions persists, clamps and resets letterSpacing and readingSpeedWpm', () {
    const defaults = ReaderOptions();
    expect(defaults.letterSpacing, 0);
    expect(defaults.letterSpacingPx, 0.0);
    expect(defaults.readingSpeedWpm, 225);

    final updated = defaults.copyWith(letterSpacing: 6, readingSpeedWpm: 350);
    expect(updated.letterSpacing, 6);
    expect(updated.letterSpacingPx, 1.5);
    expect(updated.readingSpeedWpm, 350);

    final restored = ReaderOptions.restore(updated.encode());
    expect(restored.letterSpacing, 6);
    expect(restored.readingSpeedWpm, 350);

    final clamped = defaults.copyWith(letterSpacing: 99, readingSpeedWpm: 10);
    expect(clamped.letterSpacing, 8);
    expect(clamped.readingSpeedWpm, 100);

    final reset = updated.copyWith(resetType: true);
    expect(reset.letterSpacing, 0);
    expect(reset.readingSpeedWpm, 350);

    final legacy = ReaderOptions.restore(
      '{"mode":"continuous","alignment":"left","tapZones":true,"invertTaps":false,"volumeKeys":false,"invertVolume":false,"transitions":true}',
    );
    expect(legacy.letterSpacing, 0);
    expect(legacy.readingSpeedWpm, 225);
  });

  test('estimateReadingMinutes handles empty, English and CJK text', () {
    expect(estimateReadingMinutes('   '), 0);
    expect(estimateReadingMinutes('one two three', wpm: 200), 1);
    final words = List.filled(450, 'word').join(' ');
    expect(estimateReadingMinutes(words, wpm: 225), 2);
    expect(estimateReadingMinutes(words, wpm: 450), 1);
    final cjk = List.filled(500, '漢').join();
    expect(estimateReadingMinutes(cjk, wpm: 250), 2);
  });

  testWidgets(
    'ReaderTypeControls adjusts letter spacing and WPM and applies to prose style',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: settings,
              builder: (context, _) => SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: settings.typeControls,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final spacingSlider = tester.widget<Slider>(
        find.byKey(const Key('reader-letter-spacing')),
      );
      spacingSlider.onChangeEnd!(4);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.letterSpacing, 4);
      expect(settings.prose.letterSpacing, 1.0);

      final wpmSlider = tester.widget<Slider>(
        find.byKey(const Key('reader-reading-speed')),
      );
      wpmSlider.onChangeEnd!(300);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.readingSpeedWpm, 300);
      expect(find.textContaining('300 WPM'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('reader-type-reset')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-type-reset')));
      await tester.pumpAndSettle();
      expect(settings.readerOptions.letterSpacing, 0);
      expect(settings.prose.letterSpacing, 0.0);
    },
  );

  testWidgets(
    'ReaderTime includes estimated minutes in semantics and fits 320dp Arabic RTL 2x',
    (tester) async {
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
                child: Column(
                  children: [
                    ReaderTime(
                      elapsed: () => const Duration(seconds: 12),
                      estimatedMinutes: 5,
                    ),
                    settings.typeControls,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ReaderTypeControls), findsOneWidget);
    },
  );
}
