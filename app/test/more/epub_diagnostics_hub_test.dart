import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/backup_page.dart';
import 'package:nextreader/features/library/presentation/epub_transfer_sheet.dart';
import 'package:nextreader/features/more/presentation/diagnostics_page.dart';
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';
import 'package:nextreader/features/statistics/domain/reading_profile.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _FakeStats implements StatisticsRepository {
  _FakeStats(this.stats);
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

ReadingStatistics _stats() => (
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

  testWidgets(
    'Import summary dialog and EPUB export sheet validate readiness and options',
    (tester) async {
      const book = Book(
        id: 1,
        title: 'Starlight Archive',
        author: 'A. Mercer',
        count: 10,
        hasCover: true,
      );
      var opened = false;
      EpubExportOptions? chosen;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () => showImportSummaryDialog(
                      context,
                      book: book,
                      onOpen: () => opened = true,
                    ),
                    child: const Text('Summary'),
                  ),
                  TextButton(
                    onPressed: () async {
                      chosen = await showEpubExportSheet(
                        context,
                        book: book,
                        availableChapters: 7,
                      );
                    },
                    child: const Text('ExportIncomplete'),
                  ),
                  TextButton(
                    onPressed: () async {
                      chosen = await showEpubExportSheet(
                        context,
                        book: book,
                        availableChapters: 10,
                      );
                    },
                    child: const Text('ExportComplete'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Summary'));
      await tester.pumpAndSettle();
      expect(find.text('Import summary'), findsOneWidget);
      expect(find.text('10 chapters'), findsOneWidget);
      expect(find.text('Included'), findsOneWidget);
      await tester.tap(find.text('Open book'));
      await tester.pumpAndSettle();
      expect(opened, isTrue);

      await tester.tap(find.text('ExportIncomplete'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Download the remaining 3 offline chapters before exporting.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(chosen, isNull);

      await tester.tap(find.text('ExportComplete'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Prefix chapter numbers'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Prefix chapter numbers'));
      await tester.pumpAndSettle();
      final exportBtn = find.text('Export EPUB').last;
      await tester.ensureVisible(exportBtn);
      await tester.pumpAndSettle();
      await tester.tap(exportBtn);
      await tester.pumpAndSettle();
      expect(chosen, isNotNull);
      expect(chosen!.numberedChapters, isTrue);
      expect(chosen!.includeCover, isTrue);
    },
  );

  testWidgets('BackupPage displays local folders and supported formats', (
    tester,
  ) async {
    final library = PreviewLibrary(empty: true);
    await tester.pumpWidget(
      MaterialApp(
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: BackupPage(library: library, onChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Local folders & formats'), findsOneWidget);
    expect(find.text('EPUB import/export'), findsOneWidget);
    expect(find.text('NextReader .nrb'), findsOneWidget);
  });

  testWidgets(
    'DiagnosticsPage runs integrity check, checks updates, and QuickStartTutorial steps through all 4 cards',
    (tester) async {
      final library = PreviewLibrary();
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DiagnosticsPage(library: library),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Run integrity check'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Run integrity check'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Run integrity check'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Healthy ·'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Check for updates'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Check for updates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Up to date · NextReader'), findsOneWidget);
    },
  );

  testWidgets('QuickStartTutorialPage steps cleanly through all 4 cards', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: QuickStartTutorialPage()));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 4'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Step 4 of 4'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });

  test('buildReadingProfile and SavedQuote exports format accurately', () {
    final stats = _stats();
    final profile = buildReadingProfile(stats);
    expect(profile.level, greaterThanOrEqualTo(2));
    expect(profile.visualShare, closeTo(0.5, 0.01));
    expect(profile.listeningShare, closeTo(0.5, 0.01));
    expect(profile.buddyMessage, contains('4-day streak'));
    expect(profile.formatShareSummary(stats), contains('NextReader Profile'));

    const quote = SavedQuote(
      id: 'q-export',
      text: 'Light <falls> & lingers.',
      bookTitle: 'Lanterns',
      author: 'M. Vale',
      style: QuoteStyle.ocean,
      createdAtMs: 1700000000,
    );
    expect(quote.formatMarkdown(), contains('> Light <falls> & lingers.'));
    final svg = quote.formatSvgCard();
    expect(svg, contains('<svg '));
    expect(svg, contains('#0D2538'));
    expect(svg, contains('Light &lt;falls&gt; &amp; lingers.'));
  });

  testWidgets(
    'ReadingHub displays Reading Buddy, mix chart, and QuotesPage exports quote card',
    (tester) async {
      final quotes = LocalQuoteStore();
      await quotes.save(
        const SavedQuote(
          id: 'q1',
          text: 'Lanterns glowed over the tide.',
          bookTitle: 'Harbor',
          author: 'E. Vance',
          style: QuoteStyle.sepia,
          createdAtMs: 1700000000,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingHub(repository: _FakeStats(_stats()), quotes: quotes),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Reading Buddy:'), findsOneWidget);
      expect(find.text('Reading & listening mix'), findsOneWidget);
      expect(find.textContaining('Reading 50%'), findsOneWidget);
      expect(find.textContaining('Listening 50%'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Open'), 200);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Export quote card'));
      await tester.pumpAndSettle();
      expect(find.text('Export quote card'), findsOneWidget);
      expect(find.text('Copy Markdown blockquote'), findsOneWidget);
      expect(find.text('Copy styled SVG card'), findsOneWidget);
    },
  );
}
