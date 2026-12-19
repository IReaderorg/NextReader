import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/auto_scroll.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void _expectAction(String label, {bool enabled = true, bool? toggled}) {
  expect(
    find.semantics.byLabel(label).evaluate().single,
    isSemantics(
      label: label,
      isButton: true,
      hasEnabledState: true,
      isEnabled: enabled,
      hasTapAction: enabled,
      hasToggledState: toggled != null,
      isToggled: toggled,
    ),
  );
}

void main() {
  testWidgets(
    'Reader toolbar exposes each Spanish action once with a button role',
    (tester) async {
      final progress = ValueNotifier(.5);
      addTearDown(progress.dispose);
      final actions = <String>[];
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: ReaderNavigationBar(
              index: 0,
              count: 1,
              progress: progress,
              seek: null,
              previous: null,
              next: null,
              chapters: () => actions.add('chapters'),
              onListen: () => actions.add('listen'),
              onSettings: () => actions.add('settings'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(ReaderNavigationBar)).l10n;
      for (final label in [
        strings.chapters,
        strings.bookListen,
        strings.bookPreferences,
      ]) {
        _expectAction(label);
        tester.semantics.tap(find.semantics.byLabel(label));
        await tester.pumpAndSettle();
      }
      expect(actions, ['chapters', 'listen', 'settings']);
      expect(find.semantics.byLabel(strings.autoScroll).evaluate(), isEmpty);
      expect(find.byKey(const Key('reader-progress')), findsNothing);
    },
  );

  testWidgets(
    'RTL auto-scroll reports disabled, available, running and stopped',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      final progress = ValueNotifier(0.0);
      final settings = ReadingPreferences(null);
      var ends = 0;
      final auto = ReaderAutoScroll(scroll, settings, () => ends++);
      addTearDown(scroll.dispose);
      addTearDown(progress.dispose);
      addTearDown(settings.dispose);
      addTearDown(auto.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    child: const SizedBox(height: 4000),
                  ),
                ),
                ReaderNavigationBar(
                  index: 0,
                  count: 1,
                  progress: progress,
                  seek: (_) {},
                  previous: null,
                  next: null,
                  chapters: () {},
                  autoScroll: auto,
                ),
              ],
            ),
          ),
          language: 'ar',
          scale: 1.4,
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ReaderNavigationBar));
      expect(Directionality.of(context), TextDirection.rtl);
      final label = context.l10n.autoScroll;
      _expectAction(label, enabled: false, toggled: false);
      auto.report(scroll.position);
      await tester.pumpAndSettle();
      _expectAction(label, toggled: false);
      tester.semantics.tap(find.semantics.byLabel(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(auto.running, isTrue);
      _expectAction(label, toggled: true);
      tester.semantics.tap(find.semantics.byLabel(label));
      await tester.pumpAndSettle();
      expect(auto.running, isFalse);
      _expectAction(label, toggled: false);
      expect(ends, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
