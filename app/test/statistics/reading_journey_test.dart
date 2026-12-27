import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/mira.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';
import 'statistics_fixture.dart';

// 7 January 1971, with activity on the 5th, 6th and 7th.
const ReadingJourney _journey = (
  weekly: (days: 3, target: 3, achieved: true),
  monthly: (days: 3, target: 12, achieved: false),
  bestDay: 369,
  bestDaySeconds: 1800,
  longestSessionSeconds: 900,
  months: <ReadingMonth>[
    (
      firstIndex: 358,
      dayCount: 7,
      activeDays: 3,
      seconds: 5400,
      listeningSeconds: 900,
      chapters: 6,
      books: 1,
    ),
    (
      firstIndex: 327,
      dayCount: 31,
      activeDays: 0,
      seconds: 0,
      listeningSeconds: 0,
      chapters: 0,
      books: 0,
    ),
  ],
  accessories: <String, ReadingBadge>{
    'spectacles': (
      id: 'first_chapter',
      unit: BadgeUnit.chapter,
      current: 1,
      target: 1,
      unlocked: true,
      xpReward: null,
    ),
    'scarf': (
      id: 'streak_7',
      unit: BadgeUnit.day,
      current: 3,
      target: 7,
      unlocked: false,
      xpReward: null,
    ),
    'crown': (
      id: 'books_5',
      unit: BadgeUnit.book,
      current: 1,
      target: 5,
      unlocked: false,
      xpReward: null,
    ),
  },
);

void main() {
  late StatisticsFixture store;
  late ReadingPreferences settings;

  setUp(() {
    store = StatisticsFixture(journey: _journey, fixedToday: 371);
    settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
  });

  Future<void> open(WidgetTester tester, {bool rtl = false}) async {
    await tester.pumpWidget(
      localizedFeature(
        ReadingScope(
          preferences: settings,
          child: ReadingHub(repository: store),
        ),
        language: rtl ? 'ar' : 'es',
        scale: rtl ? 2 : 1,
      ),
    );
    await tester.pumpAndSettle();
  }

  final expand = find.byKey(const Key('reading-journey'));
  final accessories = find.byKey(const Key('journey-accessories'));
  final calendar = find.byKey(const Key('journey-calendar-toggle'));
  Finder wear(String name) => find.byKey(ValueKey(('journey-wear', name)));
  Finder day(int number) => find.byKey(ValueKey(('journey-day', number)));

  testWidgets('only current unlocks can be worn and removed', (tester) async {
    await settings.update(miraAccessory: 'crown');
    await open(tester);
    expect(find.text('Vestir a Mira'), findsOneWidget);
    expect(find.bySemanticsLabel('Mira'), findsOneWidget);
    expect(settings.miraAccessory, 'crown');
    await tapVisible(tester, accessories);
    expect(wear('crown'), findsNothing);
    expect(wear('scarf'), findsNothing);
    expect(
      find.byKey(const ValueKey(('journey-locked', 'crown'))),
      findsOneWidget,
    );
    await tapVisible(tester, wear('none'));
    expect(settings.miraAccessory, 'none');
    await tapVisible(tester, wear('spectacles'));
    expect(settings.miraAccessory, 'spectacles');
    expect(find.bySemanticsLabel('Mira · Gafas'), findsOneWidget);
    await tapVisible(tester, wear('none'));
    expect(settings.miraAccessory, 'none');
    expect(store.loads, 1);
    expect(store.saves, 0);
  });

  testWidgets('private sessions and disabled statistics hide the journey', (
    tester,
  ) async {
    await open(tester);
    await tapVisible(tester, expand);
    await tapVisible(tester, calendar);
    expect(day(371), findsOneWidget);
    await settings.update(incognito: true);
    await tester.pumpAndSettle();
    expect(day(371), findsNothing);
    expect(find.byType(Mira), findsNothing);
    expect(expand, findsNothing);
    await settings.update(incognito: false, trackReading: false);
    await tester.pumpAndSettle();
    expect(accessories, findsNothing);
    expect(expand, findsNothing);
    await settings.update(trackReading: true);
    await tester.pumpAndSettle();
    await revealHub(tester, expand, earlier: true);
    expect(calendar, findsNothing);
    expect(day(371), findsNothing);
    expect(settings.miraAccessory, 'none');
    expect(store.resets, 0);
  });

  testWidgets('large RTL calendar uses the same snapshot across months', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await open(tester, rtl: true);
    final context = tester.element(find.byType(ReadingHub));
    final locale = MaterialLocalizations.of(context);
    final s = context.l10n;
    expect(Directionality.of(context), TextDirection.rtl);
    await tapVisible(tester, expand);
    expect(find.text('تحديات القراءة'), findsOneWidget);
    expect(find.text(s.journeyLongestSession), findsOneWidget);
    expect(
      find.text(s.insightGoalStatus(s.insightDays(3), s.insightDays(12))),
      findsOneWidget,
    );
    expect(day(369), findsNothing);
    await tapVisible(tester, calendar);
    await tapVisible(tester, day(369));
    expect(tester.getSize(day(369)).shortestSide, greaterThanOrEqualTo(48));
    expect(
      find.text(
        s.insightActivityDate(
          locale.formatFullDate(civilDate(369)),
          s.insightDuration(1800),
        ),
      ),
      findsOneWidget,
    );
    final previous = find.byKey(const Key('journey-previous-month'));
    await tapVisible(tester, previous);
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    expect(find.text(locale.formatMonthYear(civilDate(334))), findsOneWidget);
    expect(day(369), findsNothing);
    expect(day(334), findsOneWidget);
    expect(day(364), findsOneWidget);
    final next = find.byKey(const Key('journey-next-month'));
    await tapVisible(tester, next);
    expect(tester.widget<IconButton>(next).onPressed, isNull);
    expect(day(371), findsOneWidget);
    expect(day(372), findsNothing);
    expect(store.loads, 1);
    expect(tester.takeException(), isNull);
  });
}
