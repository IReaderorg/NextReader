import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'appearance_controls.dart';

Future<AppStrings> _open(
  WidgetTester tester,
  ReadingPreferences settings,
  Future<void> Function(BuildContext, ReadingPreferences) show,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: IconButton(
            onPressed: () => show(context, settings),
            icon: const Icon(Icons.settings),
          ),
        ),
      ),
    ),
  );
  final s = tester.element(find.byType(Scaffold)).l10n;
  await tester.tap(find.byType(IconButton));
  await tester.pumpAndSettle();
  return s;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'performance override can be removed without losing thumbnail or feedback choices',
    (tester) async {
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      await settings.update(
        thumbnailQuality: ThumbnailQuality.ultra,
        disableHapticFeedback: false,
        disableLoadingAnimations: true,
      );
      final library = PreviewLibrary(empty: true);
      final s = await _open(
        tester,
        settings,
        (context, prefs) =>
            showGeneralPreferences(context, prefs, library, () {}),
      );
      final maxPerf = find.text(s.optionsMaxPerformance);
      await tester.scrollUntilVisible(
        maxPerf,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(maxPerf);
      await tester.pumpAndSettle();
      expect(settings.effectiveThumbnailQuality, ThumbnailQuality.low);
      expect(settings.hapticsDisabled, isTrue);
      expect(settings.staticLoading, isTrue);
      final restored = ReadingPreferences(store);
      addTearDown(restored.dispose);
      expect(restored.maxPerformanceMode, isTrue);
      expect(restored.thumbnailQuality, ThumbnailQuality.ultra);
      expect(restored.disableHapticFeedback, isFalse);
      await tester.tap(maxPerf);
      await tester.pumpAndSettle();
      expect(settings.effectiveThumbnailQuality, ThumbnailQuality.ultra);
      expect(settings.hapticsDisabled, isFalse);
      expect(settings.staticLoading, isTrue);
    },
  );

  testWidgets('toolbar default clears only the toolbar accent across reopen', (
    tester,
  ) async {
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    addTearDown(settings.dispose);
    await settings.update(
      customPrimaryColor: 0x123456,
      customSecondaryColor: 0x345678,
      customToolbarColor: 0x654321,
    );
    final s = await _open(tester, settings, showAppearancePreferences);
    await openAppearanceColor(tester, 'appearance-toolbar-color');
    final reset = find.widgetWithText(ChoiceChip, s.optionsAccentDefault);
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    final restored = ReadingPreferences(store);
    addTearDown(restored.dispose);
    expect(restored.customToolbarColor, isNull);
    expect(restored.customPrimaryColor, 0xFF123456);
    expect(restored.customSecondaryColor, 0xFF345678);
  });
}
