import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/achievements.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/quotes_page.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InterruptedQuotes extends Fake implements QuoteRepository {
  int loads = 0;
  bool unavailable = true;
  bool failCount = false;

  @override
  Future<List<SavedQuote>> load({String? query}) async {
    loads++;
    if (unavailable) throw StateError('Storage unavailable');
    return const [];
  }

  @override
  Future<int> count() async {
    if (failCount) throw StateError('count unavailable');
    return 2;
  }
}

class _RecordingQuotes extends MemoryQuoteStore {
  _RecordingQuotes()
    : super(
        exportFixture: const (
          plain: 'Engine-rendered text',
          markdown: '> Engine-rendered text',
          svg: '<svg></svg>',
        ),
      );

  SavedQuote? submitted;
  bool failSave = false;
  bool failDelete = false;
  bool failExport = false;
  int prepared = 0;
  String? query;
  (int, int, int)? palette;

  @override
  Future<List<SavedQuote>> load({String? query}) {
    this.query = query;
    return super.load(query: query);
  }

  @override
  Future<SavedQuote> save(SavedQuote quote) async {
    submitted = quote;
    if (failSave) throw const FormatException('private engine detail');
    return super.save(quote);
  }

  @override
  Future<void> delete(SavedQuote quote) async {
    if (failDelete) throw StateError('another edit');
    return super.delete(quote);
  }

  @override
  Future<QuoteExports> exports(
    SavedQuote quote, {
    required int background,
    required int foreground,
    required int accent,
  }) async {
    prepared++;
    if (failExport) throw StateError('stale revision');
    palette = (background, foreground, accent);
    return super.exports(
      quote,
      background: background,
      foreground: foreground,
      accent: accent,
    );
  }
}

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

  testWidgets('a failed quote count does not hide reading statistics', (
    tester,
  ) async {
    final quotes = _InterruptedQuotes()..failCount = true;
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
    expect(find.text('Could not load the quote count.'), findsOneWidget);
    await tester.ensureVisible(find.text('Retry'));
    await tester.pumpAndSettle();
    quotes.failCount = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('2 saved quote cards'), findsOneWidget);
    expect(quotes.loads, 0);
  });

  for (final lang in ['ar', 'fa']) {
    testWidgets(
      'only visible quote cards prepare exports on narrow RTL screens in $lang',
      (tester) async {
        final quotes = _RecordingQuotes();
        for (var i = 0; i < 500; i++) {
          await quotes.save(SavedQuote(text: '🌊 $i', bookTitle: 'الكتاب'));
        }
        await tester.binding.setSurfaceSize(const Size(320, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            locale: Locale(lang),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.4)),
              child: child!,
            ),
            home: QuotesPage(repository: quotes),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(QuotesPage));
        final strings = context.l10n;
        expect(Directionality.of(context), TextDirection.rtl);
        expect(
          find.text(
            lang == 'ar' ? 'الاقتباسات المحفوظة' : 'نقل‌قول‌های ذخیره‌شده',
          ),
          findsOneWidget,
        );
        expect(quotes.prepared, inInclusiveRange(1, 20));
        await tester.tap(find.byTooltip(strings.quoteExport).first);
        await tester.pumpAndSettle();
        expect(find.text(strings.quoteCopyPlain), findsOneWidget);
        expect(find.text(strings.quoteCopyMarkdown), findsOneWidget);
        expect(find.text(strings.quoteCopySvg), findsOneWidget);
        expect(find.text('Copy Markdown blockquote'), findsNothing);
      },
    );
  }

  testWidgets(
    'gallery reports load failure and retries in the selected language',
    (tester) async {
      final quotes = _InterruptedQuotes();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: QuotesPage(repository: quotes),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Reintentar'), findsOneWidget);
      expect(find.textContaining('Storage unavailable'), findsNothing);
      quotes.unavailable = false;
      await tester.tap(find.text('Reintentar'));
      await tester.pumpAndSettle();
      expect(find.text('Aún no hay citas guardadas'), findsOneWidget);
    },
  );

  testWidgets('hub reads a count without loading the quote gallery', (
    tester,
  ) async {
    final quotes = _InterruptedQuotes();
    await tester.pumpWidget(
      MaterialApp(
        home: ReadingHub(
          repository: _FakeStatsRepo(_sampleStats()),
          quotes: quotes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(quotes.loads, 0);
    await tester.scrollUntilVisible(find.text('Saved quotes'), 200);
    expect(find.text('2 saved quote cards'), findsOneWidget);
  });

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

  testWidgets(
    'gallery searches through the engine, copies its output and recovers from failures',
    (tester) async {
      final quotes = _RecordingQuotes();
      await quotes.save(
        const SavedQuote(
          text: 'Harbor',
          bookTitle: 'Lights',
          style: QuoteStyle.ocean,
        ),
      );
      quotes.failExport = true;
      await tester.pumpWidget(
        MaterialApp(home: QuotesPage(repository: quotes)),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Could not prepare this quote for export.'),
        findsOneWidget,
      );
      quotes.failExport = false;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(quotes.palette, (0xFF0D2538, 0xFFE6F4FA, 0xFF64B5F6));
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.tap(find.byTooltip('Copy quote'));
      await tester.pumpAndSettle();
      expect(copied, 'Engine-rendered text');
      await tester.tap(find.byTooltip('Export quote card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy Markdown blockquote'));
      await tester.pumpAndSettle();
      expect(copied, '> Engine-rendered text');
      expect(find.text('Copy Markdown blockquote'), findsNothing);
      expect(find.text('Markdown quote copied.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '  LIGHTS  ');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(quotes.query, '  LIGHTS  ');
      quotes.failDelete = true;
      await tester.tap(find.byTooltip('Delete quote'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not delete this quote. Refresh and try again.'),
        findsOneWidget,
      );
      expect(await quotes.count(), 1);
      quotes.failDelete = false;
      await tester.tap(find.byTooltip('Delete quote'));
      await tester.pumpAndSettle();
      expect(await quotes.count(), 0);
    },
  );

  testWidgets(
    'editing preserves the displayed revision and keeps failed drafts',
    (tester) async {
      final quotes = _RecordingQuotes();
      final saved = await quotes.save(
        const SavedQuote(text: 'Moon', bookTitle: 'Sky'),
      );
      await tester.pumpWidget(
        MaterialApp(home: QuotesPage(repository: quotes)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit quote'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('quote-text')),
        'Edited moon',
      );
      quotes.failSave = true;
      await tester.ensureVisible(find.text('Save quote'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save quote'));
      await tester.pumpAndSettle();
      expect(quotes.submitted!.id, saved.id);
      expect(quotes.submitted!.updatedAtMs, saved.updatedAtMs);
      expect(quotes.submitted!.createdAtMs, saved.createdAtMs);
      expect(find.textContaining('private engine detail'), findsNothing);
      expect(find.textContaining('Could not save this quote.'), findsOneWidget);
      expect(find.text('Edited moon'), findsWidgets);
      quotes.failSave = false;
      await tester.ensureVisible(find.text('Save quote'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save quote'));
      await tester.pumpAndSettle();
      expect((await quotes.load()).single.text, 'Edited moon');
    },
  );

  testWidgets('ReadingHub renders badges and QuoteEditorSheet saves a quote', (
    tester,
  ) async {
    final quotes = _RecordingQuotes();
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

    expect(quotes.submitted!.id, isEmpty);
    expect(quotes.submitted!.createdAtMs, 0);
    expect(quotes.submitted!.updatedAtMs, 0);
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
