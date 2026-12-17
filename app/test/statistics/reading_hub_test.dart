import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';

import 'statistics_fixture.dart';

void main() {
  late StatisticsFixture store;
  setUp(() => store = StatisticsFixture());
  Future<void> open(WidgetTester tester, {bool rtl = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: rtl ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(rtl ? 2 : 1)),
          child: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showReadingHub(context, repository: store),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'summary, goals, active-day average and reading mode totals share a snapshot',
    (tester) async {
      store.goals = (dailyMinutes: 30, weeklyMinutes: 120, monthlyMinutes: 0);
      await open(tester);
      expect(find.text('Reading Hub'), findsOneWidget);
      expect(find.text('1h 30m'), findsWidgets);
      expect(find.text('1h 15m'), findsOneWidget);
      // Both listening time and the average session duration are 15 minutes.
      expect(find.text('15m'), findsNWidgets(2));
      expect(find.text('120 WPM'), findsOneWidget);
      final values = tester
          .widgetList<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          )
          .map((v) => v.value);
      expect(values, containsAll([1.0, 0.5]));
      expect(store.loads, 1);
    },
  );
  testWidgets(
    'goal changes validate, retain failed drafts and update the dashboard on success',
    (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('Edit goals'));
      final daily = find.byKey(const Key('goal-daily'));
      await tester.enterText(daily, '1500');
      await tap(tester, find.text('Save'));
      expect(store.saves, 0);
      expect(find.textContaining('1440'), findsWidgets);
      await tester.enterText(daily, '45');
      store.failSave = true;
      await tap(tester, find.text('Save'));
      expect(find.text('45'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      store.failSave = false;
      await tap(tester, find.text('Save'));
      expect(store.goals.dailyMinutes, 45);
      expect(store.loads, 2);
      expect(store.saves, 1);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    },
  );
  testWidgets('reset is explicit and keeps saved goals', (tester) async {
    store.goals = (dailyMinutes: 30, weeklyMinutes: 0, monthlyMinutes: 0);
    await open(tester);
    await tap(tester, find.byTooltip('Reset statistics'));
    await tap(tester, find.text('Cancel'));
    expect(store.resets, 0);
    await tap(tester, find.byTooltip('Reset statistics'));
    await tap(tester, find.text('Reset'));
    expect(store.resets, 1);
    expect(store.goals.dailyMinutes, 30);
    expect(store.loads, 2);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0,
    );
  });
  testWidgets(
    'load errors are recoverable and a zero reading history is useful',
    (tester) async {
      store.failLoad = true;
      await open(tester);
      expect(find.textContaining('private'), findsNothing);
      store.failLoad = false;
      store.empty = true;
      await tap(tester, find.text('Retry'));
      expect(find.text('Reading goals'), findsOneWidget);
      expect(find.text('No sessions yet'), findsOneWidget);
      expect(store.loads, 2);
    },
  );
  testWidgets(
    'activity details step back and forward without loading the account again',
    (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('Earlier days'));
      expect(find.text('No activity'), findsOneWidget);
      await tap(tester, find.byTooltip('Later days'));
      expect(find.text('No activity'), findsNothing);
      expect(store.loads, 1);
    },
  );
  testWidgets('RTL and two-times type fit on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    store.goals = (dailyMinutes: 40, weeklyMinutes: 120, monthlyMinutes: 800);
    await open(tester, rtl: true);
    expect(tester.takeException(), isNull);
    await tap(tester, find.byTooltip('Edit goals'));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('goal-daily')), findsOneWidget);
  });
}
