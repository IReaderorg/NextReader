import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void main() {
  testWidgets(
    'alignment keeps the mode selected before the next reader sheet frame',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (context, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: ReaderNavigationControls.sections(
                    context,
                    settings,
                  ),
                ),
              ),
            ),
          ),
          language: 'ar',
        ),
      );
      await tester.pumpAndSettle();

      // Both taps hit the currently displayed sheet before it can rebuild.
      await tester.tap(find.byKey(const Key('reader-mode-paged')));
      expect(settings.readerOptions.mode, ReadingMode.paged);
      await tester.tap(find.byIcon(Icons.format_align_justify_rounded));
      await tester.pumpAndSettle();
      expect(settings.readerOptions.alignment, ProseAlignment.justify);
      expect(settings.readerOptions.mode, ReadingMode.paged);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mode, tap zones and alignment controls are usable at large text in RTL',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 740),
                textScaler: TextScaler.linear(1.6),
              ),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: settings,
                    builder: (context, _) =>
                        ReaderNavigationControls(settings: settings),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      expect(find.text('Tap Zones'), findsNothing);
      expect(find.text('Infinite'), findsOneWidget);
      await tap(find.byKey(const Key('reader-mode-infinite')));
      expect(settings.readerOptions.mode, ReadingMode.infinite);
      expect(
        ReaderOptions.restore(settings.readerOptions.encode()).mode,
        ReadingMode.infinite,
      );
      await tap(find.text('Page Mode'));
      expect(settings.readerOptions.mode, ReadingMode.paged);
      await tap(find.text('Tap Zones'));
      expect(settings.readerOptions.tapZones, isFalse);
      await tap(find.byTooltip('Text Align Justify'));
      expect(settings.readerOptions.alignment, ProseAlignment.justify);
      expect(tester.takeException(), isNull);
    },
  );
}
