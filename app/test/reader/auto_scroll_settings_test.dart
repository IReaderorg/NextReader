import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('ReaderOptions persists autoScrollIntervalMs with bounds and scales scrollDuration', () {
    const defaults = ReaderOptions();
    expect(defaults.autoScrollIntervalMs, 16);
    expect(defaults.scrollSpeed, 1);

    final encoded = defaults.encode();
    expect(encoded.length, lessThan(900));

    final modified = defaults.copyWith(
      scrollSpeed: 4,
      autoScrollIntervalMs: 24,
    );
    final restored = ReaderOptions.restore(modified.encode());
    expect(restored.scrollSpeed, 4);
    expect(restored.autoScrollIntervalMs, 24);

    expect(defaults.copyWith(autoScrollIntervalMs: 2).autoScrollIntervalMs, 8);
    expect(
      defaults.copyWith(autoScrollIntervalMs: 99).autoScrollIntervalMs,
      40,
    );

    final missingKey = jsonDecode(defaults.encode()) as Map<String, Object?>;
    missingKey.remove('autoScrollIntervalMs');
    expect(
      ReaderOptions.restore(jsonEncode(missingKey)).autoScrollIntervalMs,
      16,
    );

    final invalidKey = jsonDecode(defaults.encode()) as Map<String, Object?>;
    invalidKey['autoScrollIntervalMs'] = 100;
    expect(
      ReaderOptions.restore(jsonEncode(invalidKey)).autoScrollIntervalMs,
      16,
    );

    expect(
      defaults.scrollDuration(100, 2),
      const Duration(microseconds: 100 * 2 * 16000),
    );
    expect(
      modified.scrollDuration(100, 2),
      const Duration(microseconds: 100 * 2 * 24000 ~/ 4),
    );
  });

  testWidgets(
    'ReaderNavigationControls shows auto-scroll sliders in continuous mode and hides in paged mode',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (context, _) =>
                    ReaderNavigationControls(settings: settings),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final speedFinder = find.byKey(const Key('reader-autoscroll-speed'));
      final intervalFinder = find.byKey(
        const Key('reader-autoscroll-interval'),
      );
      expect(speedFinder, findsOneWidget);
      expect(intervalFinder, findsOneWidget);

      await tester.ensureVisible(speedFinder);
      final speedSlider = tester.widget<Slider>(speedFinder);
      speedSlider.onChanged!(5);
      speedSlider.onChangeEnd!(5);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.scrollSpeed, 5);

      await tester.ensureVisible(intervalFinder);
      final intervalSlider = tester.widget<Slider>(intervalFinder);
      intervalSlider.onChanged!(28);
      intervalSlider.onChangeEnd!(28);
      await tester.pumpAndSettle();
      expect(settings.readerOptions.autoScrollIntervalMs, 28);

      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(mode: ReadingMode.paged),
      );
      await tester.pumpAndSettle();
      expect(speedFinder, findsNothing);
      expect(intervalFinder, findsNothing);
    },
  );

  testWidgets(
    'auto-scroll sliders render cleanly on 320x680 Arabic RTL at 2x text scale',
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
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReaderNavigationControls(settings: settings),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('reader-autoscroll-interval')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
