import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/achievements.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/quotes_page.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _FakeStatsRepo implements StatisticsRepository {
  _FakeStatsRepo(this.stats);
  final ReadingStatistics stats;

  @override
  Future<void> clearReadingStatistics() async {}

  @override
  Future<ReadingStatistics> readingStatistics(int today) async => stats;

  @override
  Future<bool> recordReading(ReadingSession session) async => true;

  @override
  Future<void> setReadingGoals(ReadingGoals goals) async {}
}

ReadingStatistics _sampleStats() => (
  today: 20000,
  totalSeconds: 4200,
  listeningSeconds: 2100,
  todaySeconds: 1800,
  weekSeconds: 4200,
  monthSeconds: 4200,
  chapters: 28,
  books: 2,
  words: 62000,
  wordsPerMinute: 250,
  sessions: 9,
  activeDays: 4,
  currentStreak: 4,
  longestStreak: 4,
  lastDay: 20000,
  goals: (dailyMinutes: 30, weeklyMinutes: 120, monthlyMinutes: 600),
  days: const [],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('evaluateBadges unlocks earned milestones and tracks progress', () {
    final badges = evaluateBadges(_sampleStats());
    final byId = {for (final b in badges) b.id: b};

    expect(byId['first_chapter']!.unlocked, isTrue);
    expect(byId['page_turner']!.unlocked, isTrue);
    expect(byId['novel_devotee']!.unlocked, isFalse);
    expect(byId['streak_3']!.unlocked, isTrue);
    expect(byId['streak_7']!.unlocked, isFalse);
    expect(byId['hour_reader']!.unlocked, isTrue);
    expect(byId['audio_explorer']!.unlocked, isTrue);
    expect(byId['wordsmith']!.unlocked, isTrue);
  });

  test('LocalQuoteStore persists, updates, and deletes quotes', () async {
    final store = LocalQuoteStore();
    expect(await store.load(), isEmpty);

    const quote = SavedQuote(
      id: 'q1',
      text: 'The harbor mist lifted slowly.',
      bookTitle: 'Lanterns',
      author: 'M. Vale',
      chapterTitle: 'Chapter 1',
      style: QuoteStyle.ocean,
      createdAtMs: 1700000000,
    );
    expect(quote.formatCopy(), contains('“The harbor mist lifted slowly.”'));

    await store.save(quote);
    final loaded = await LocalQuoteStore().load();
    expect(loaded, hasLength(1));
    expect(loaded.single.style, QuoteStyle.ocean);

    await store.delete('q1');
    expect(await store.load(), isEmpty);
  });

  testWidgets('ReadingHub renders badges and QuoteEditorSheet saves a quote', (
    tester,
  ) async {
    final quotes = LocalQuoteStore();
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: _FakeStatsRepo(_sampleStats()),
          quotes: quotes,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Reading badges'), findsOneWidget);
    expect(find.text('First Chapter'), findsOneWidget);
    expect(find.text('Saved quotes'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('New quote'), 200);
    await tester.tap(find.text('New quote'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('quote-text')),
      'A pale green flare rose into the fog.',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quote-book')),
      'Harbor Signals',
    );
    await tester.ensureVisible(find.text('Forest'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forest'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save quote'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save quote'));
    await tester.pumpAndSettle();

    expect(find.text('1 saved quote card'), findsOneWidget);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(QuoteCard), findsOneWidget);
    expect(find.text('A pale green flare rose into the fog.'), findsOneWidget);
  });

  testWidgets('AboutPage navigates to Changelog and Help & FAQ', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.pumpAndSettle();

    expect(find.text('About NextReader'), findsOneWidget);
    expect(find.text('Changelog'), findsOneWidget);
    expect(find.text('Help & FAQ'), findsOneWidget);
    expect(find.text('Open-source licenses'), findsOneWidget);

    await tester.tap(find.text('Changelog'));
    await tester.pumpAndSettle();
    expect(find.text('IReader Migration Preview'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Help & FAQ'));
    await tester.pumpAndSettle();
    expect(find.text('How do I add novel sources?'), findsOneWidget);
  });
}
