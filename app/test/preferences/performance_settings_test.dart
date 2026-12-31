import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/motion.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/features/preferences/settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';
import '../support/artwork.dart';

final Uint8List _samplePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

class _CoverLibrary extends PreviewLibrary {
  _CoverLibrary() : super(empty: true);
  @override
  Future<Uint8List?> cover(int id) async => _samplePng;
}

void main() {
  test('ReadingPreferences persists performance controls and computes effective flags', () async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final store = await SharedPreferences.getInstance();
    final prefs = ReadingPreferences(store);

    expect(prefs.maxPerformanceMode, isFalse);
    expect(prefs.thumbnailQuality, ThumbnailQuality.high);
    expect(prefs.disableHapticFeedback, isFalse);
    expect(prefs.disableLoadingAnimations, isFalse);
    expect(prefs.reduceMotion, isFalse);
    expect(prefs.staticLoading, isFalse);
    expect(prefs.hapticsDisabled, isFalse);
    expect(prefs.coverDecodeBudget(200, 3), 384);

    await prefs.update(
      maxPerformanceMode: true,
      thumbnailQuality: ThumbnailQuality.low,
      disableHapticFeedback: true,
      disableLoadingAnimations: true,
    );
    expect(prefs.reduceMotion, isTrue);
    expect(prefs.staticLoading, isTrue);
    expect(prefs.hapticsDisabled, isTrue);
    expect(prefs.coverDecodeBudget(200, 3), 128);

    final reloaded = ReadingPreferences(store);
    expect(reloaded.maxPerformanceMode, isTrue);
    expect(reloaded.thumbnailQuality, ThumbnailQuality.low);
    expect(reloaded.disableHapticFeedback, isTrue);
    expect(reloaded.disableLoadingAnimations, isTrue);
  });

  testWidgets(
    'Max performance mode disables animations and theme transitions immediately',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        Omnira(library: PreviewLibrary(), preferences: store),
      );
      await tester.pumpAndSettle();

      var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeAnimationDuration, kThemeAnimationDuration);

      final bodyContext = tester.element(find.byType(Scaffold).first);
      await ReadingScope.maybeOf(bodyContext)!.update(maxPerformanceMode: true);
      await tester.pumpAndSettle();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeAnimationDuration, Duration.zero);
      expect(
        MediaQuery.disableAnimationsOf(
          tester.element(find.byType(Scaffold).first),
        ),
        isTrue,
      );
    },
  );

  testWidgets('ThumbnailQuality caps BookCover decode width', (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final store = await SharedPreferences.getInstance();
    final prefs = ReadingPreferences(store);
    final library = _CoverLibrary();
    const book = Book(
      id: 1,
      title: 'Cover Test',
      author: 'Author',
      count: 1,
      hasCover: true,
    );

    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1200, 1800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ReadingScope(
        preferences: prefs,
        child: MaterialApp(
          home: Scaffold(
            body: BookCover(book: book, library: library, width: 200),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    int? decodedWidth() {
      final image = tester.widget<Image>(bookImages()).image;
      return image is ResizeImage ? image.width : null;
    }

    expect(decodedWidth(), 384);

    for (final q in [
      ThumbnailQuality.low,
      ThumbnailQuality.medium,
      ThumbnailQuality.ultra,
    ]) {
      await prefs.update(thumbnailQuality: q);
      await tester.pumpAndSettle();
      expect(decodedWidth(), q.maxPixels);
    }
  });

  testWidgets(
    'LoadingBar and LoadingSpinner switch to static values and triggerHaptic honors disableHapticFeedback',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);

      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add('${call.arguments}');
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

      await tester.pumpWidget(
        ReadingScope(
          preferences: prefs,
          child: MaterialApp(
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Scaffold(
              body: Column(
                children: [
                  const LoadingBar(),
                  const LoadingSpinner(strokeWidth: 2),
                  Builder(
                    builder: (context) => TextButton(
                      onPressed: () => triggerHaptic(context),
                      child: const Text('Tap'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNull,
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        isNull,
      );

      await tester.tap(find.text('Tap'));
      expect(haptics, hasLength(1));

      await prefs.update(
        disableLoadingAnimations: true,
        disableHapticFeedback: true,
      );
      await tester.pump();

      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNotNull,
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        isNotNull,
      );

      await tester.tap(find.text('Tap'));
      expect(haptics, hasLength(1));
    },
  );

  testWidgets(
    'Settings search finds Performance, toggles controls, and fits narrow Arabic RTL at 2x scale',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);
      final library = PreviewLibrary(empty: true);

      await tester.pumpWidget(
        ReadingScope(
          preferences: prefs,
          child: MaterialApp(
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: SettingsPage(
              settings: prefs,
              library: library,
              onChanged: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.search_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'thumbnail');
      await tester.pumpAndSettle();
      expect(find.text('General'), findsOneWidget);

      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();
      final maxPerf = find.text('Max performance mode');
      await tester.scrollUntilVisible(
        maxPerf,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(maxPerf);
      await tester.pumpAndSettle();
      expect(prefs.maxPerformanceMode, isTrue);
      expect(prefs.effectiveThumbnailQuality, ThumbnailQuality.low);
      expect(prefs.thumbnailQuality, ThumbnailQuality.high);
      final quality = find.byType(PopupMenuButton<ThumbnailQuality>);
      await tester.scrollUntilVisible(
        quality,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<PopupMenuButton<ThumbnailQuality>>(quality).enabled,
        isFalse,
      );
      await tester.ensureVisible(maxPerf);
      await tester.pumpAndSettle();
      await tester.tap(maxPerf);
      await tester.pumpAndSettle();
      expect(prefs.effectiveThumbnailQuality, ThumbnailQuality.high);
      await tester.ensureVisible(quality);
      await tester.pumpAndSettle();
      await tester.tap(quality);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<ThumbnailQuality>,
          'Low (128 px)',
        ),
      );
      await tester.pumpAndSettle();
      expect(prefs.thumbnailQuality, ThumbnailQuality.low);

      // Narrow Arabic RTL at 2x text scale.
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        localizedFeature(
          ReadingScope(
            preferences: prefs,
            child: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showGeneralPreferences(
                    context,
                    prefs,
                    PreviewLibrary(empty: true),
                    () {},
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
          language: 'ar',
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('الأداء'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('الأداء'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
