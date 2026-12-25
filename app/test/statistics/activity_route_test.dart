import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/more/presentation/more_page.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'statistics_fixture.dart';

void main() {
  testWidgets(
    'reader defaults persist and the actual statistics repository opens from More',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final initial = ReadingPreferences(prefs);
      expect(initial.trackReading, isTrue);
      expect(initial.showPageNumber, isTrue);
      expect(initial.showCurrentTime, isFalse);
      expect(initial.keepScreenOn, isFalse);
      await initial.update(
        trackReading: false,
        showPageNumber: false,
        showCurrentTime: true,
        keepScreenOn: true,
      );
      initial.dispose();
      final restored = ReadingPreferences(prefs);
      expect(restored.trackReading, isFalse);
      expect(restored.showPageNumber, isFalse);
      expect(restored.showCurrentTime, isTrue);
      expect(restored.keepScreenOn, isTrue);
      restored.dispose();
      final stats = StatisticsFixture();
      final library = PreviewLibrary();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        NextReader(library: library, preferences: prefs, statistics: stats),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-time')), findsOneWidget);
      expect(find.byKey(const Key('reader-position')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('More').first);
      await tester.pumpAndSettle();
      final hub = find.byIcon(Icons.insights_outlined);
      await tester.scrollUntilVisible(
        hub,
        200,
        scrollable: find.descendant(
          of: find.byType(MorePage),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(hub.hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(ReadingHub), findsOneWidget);
      expect(stats.loads, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
