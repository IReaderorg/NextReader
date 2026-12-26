import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'statistics_fixture.dart';

void main() {
  late StatisticsFixture store;
  setUp(() => store = StatisticsFixture());
  Future<void> open(
    WidgetTester tester, {
    bool rtl = false,
    String locale = 'en',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        theme: rtl ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(rtl ? 2 : 1)),
          child: child!,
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
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  LinearProgressIndicator goal(WidgetTester tester, String period) =>
      tester.widget<LinearProgressIndicator>(
        find.byWidgetPredicate(
          (widget) =>
              widget is LinearProgressIndicator &&
              widget.semanticsLabel == period,
        ),
      );

  testWidgets(
    'summary, goals, active-day average and reading mode totals share a snapshot',
    (tester) async {
      store.goals = (dailyMinutes: 30, weeklyMinutes: 120, monthlyMinutes: 0);
      await open(tester);
      expect(find.text('Reading Hub'), findsOneWidget);
      expect(find.text('1h 30m'), findsWidgets);
      await revealHub(tester, find.text('Reading goals'));
      expect(goal(tester, 'Daily').value, 1.0);
      expect(goal(tester, 'Weekly').value, 0.5);
      await revealHub(tester, find.text('120 WPM'));
      expect(find.text('1h 15m'), findsOneWidget);
      // Both listening time and the average session duration are 15 minutes.
      expect(find.text('15m'), findsNWidgets(2));
      expect(find.text('120 WPM'), findsOneWidget);
      expect(store.loads, 1);
    },
  );
  testWidgets(
    'goal changes validate, retain failed drafts and update the dashboard on success',
    (tester) async {
      await open(tester);
      await revealHub(tester, find.byTooltip('Edit goals'));
      await tap(tester, find.byTooltip('Edit goals'));
      final daily = find.byKey(const Key('goal-daily'));
      await tester.enterText(daily, '1500');
      await tap(tester, find.text('Save'));
      expect(store.saves, 0);
      expect(store.loads, 2);
      expect(find.textContaining('1,440'), findsWidgets);
      await tester.enterText(daily, '45');
      store.failSave = true;
      await tap(tester, find.text('Save'));
      expect(find.text('45'), findsOneWidget);
      expect(
        find.text('Could not save your goals. Try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      expect(store.saves, 0);
      expect(store.loads, 3);
      store.failSave = false;
      await tap(tester, find.text('Retry'));
      expect(store.goals.dailyMinutes, 45);
      // One initial snapshot, one conflict check per attempt, and exactly
      // one dashboard reload after the successful write.
      expect(store.loads, 5);
      expect(store.saves, 1);
      expect(goal(tester, 'Daily').value, closeTo(2 / 3, 0.001));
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
    await revealHub(tester, find.text('Reading goals'));
    expect(goal(tester, 'Daily').value, 0);
  });

  testWidgets('a reset prompt cannot carry over to another library', (
    tester,
  ) async {
    final active = ValueNotifier(store);
    addTearDown(active.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: active,
          builder: (context, repository, _) =>
              ReadingHub(repository: repository),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Reset statistics'));
    expect(find.text('Reset'), findsOneWidget);
    final other = StatisticsFixture()..empty = true;
    active.value = other;
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
    expect(find.text('Reset', skipOffstage: false), findsNothing);
    expect(store.resets, 0);
    expect(other.resets, 0);
    expect(other.loads, 1);
    expect(find.text('No sessions yet'), findsOneWidget);
    expect(find.text('120 WPM'), findsNothing);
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
      expect(find.text('No sessions yet'), findsOneWidget);
      await revealHub(tester, find.text('Reading goals'));
      expect(find.text('Reading goals'), findsOneWidget);
      expect(store.loads, 2);
    },
  );
  testWidgets(
    'activity details step back and forward without loading the account again',
    (tester) async {
      await open(tester);
      await revealHub(tester, find.byTooltip('Earlier days'));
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
    await open(tester, rtl: true, locale: 'ar');
    expect(tester.takeException(), isNull);
    final context = tester.element(find.byType(ReadingHub));
    expect(Directionality.of(context), TextDirection.rtl);
    final edit = find.byTooltip(context.l10n.insightEditGoals);
    await revealHub(tester, find.text('شارات القراءة'));
    expect(find.text('شارات القراءة'), findsOneWidget);
    expect(find.text('الفصل الأول'), findsOneWidget);
    await revealHub(tester, edit, earlier: true);
    await tap(tester, edit);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('goal-daily')), findsOneWidget);
  });

  testWidgets(
    'an older server can omit the profile and still show history and goals',
    (tester) async {
      store.legacy = true;
      await open(tester);
      expect(find.byTooltip('Copy reading profile'), findsNothing);
      await revealHub(tester, find.text('Reading goals'));
      expect(find.text('Reading goals'), findsOneWidget);
      await revealHub(tester, find.text('120 WPM'));
      expect(find.text('120 WPM'), findsOneWidget);
      expect(find.text('Reading badges'), findsNothing);
      expect(store.loads, 1);
    },
  );

  for (final locale in ['en', 'es']) {
    testWidgets(
      'the $locale profile, prompt and copied summary use one engine snapshot',
      (tester) async {
        store = StatisticsFixture(snapshot: earnedProfile);
        final messenger = tester.binding.defaultBinaryMessenger;
        String? copied;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await open(tester, locale: locale);
        final spanish = locale == 'es';
        expect(
          find.text(
            spanish
                ? 'Nivel 3 · Estudioso de capítulos'
                : 'Level 3 · Chapter Scholar',
          ),
          // Both the Reading Buddy and the progress summary show the rank.
          findsNWidgets(2),
        );
        expect(
          find.textContaining(spanish ? '4 días seguidos' : '4-day streak'),
          findsOneWidget,
        );
        expect(copied, isNull);
        await tap(
          tester,
          find.byTooltip(
            spanish ? 'Copiar perfil de lectura' : 'Copy reading profile',
          ),
        );
        expect(
          copied,
          contains(spanish ? 'Perfil de Omnira' : 'Omnira Profile'),
        );
        expect(copied, contains(spanish ? 'Insignias: 6/9' : 'Badges: 6/9'));
        expect(copied, contains(spanish ? '1 h 10 min' : '1h 10m'));
        expect(copied, contains(spanish ? '4 días' : '4 days'));
        final firstChapter = find.text(
          spanish ? 'Primer capítulo' : 'First Chapter',
        );
        await revealHub(tester, firstChapter);
        expect(firstChapter, findsOneWidget);
        final progress = spanish ? '28/100 cap.' : '28/100 ch';
        final compact = find.text('28 / 100');
        expect(tester.widget<Text>(compact).semanticsLabel, progress);
        await tap(tester, compact);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(progress),
          ),
          findsOneWidget,
        );
        expect(store.loads, 1);
      },
    );
  }
}
