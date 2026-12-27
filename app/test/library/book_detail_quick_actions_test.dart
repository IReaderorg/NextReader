import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_transfers.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../statistics/statistics_fixture.dart' show revealHub;

class _FakeStats implements StatisticsRepository {
  _FakeStats({required this.totalSeconds, required this.activeDays});
  final int totalSeconds;
  final int activeDays;

  @override
  Future<ReadingStatistics> readingStatistics(int today) async => (
    today: today,
    totalSeconds: totalSeconds,
    listeningSeconds: 0,
    todaySeconds: 300,
    weekSeconds: totalSeconds,
    monthSeconds: totalSeconds,
    chapters: 4,
    books: 1,
    words: 1200,
    wordsPerMinute: 200,
    sessions: 2,
    activeDays: activeDays,
    currentStreak: 2,
    longestStreak: 3,
    lastDay: today,
    goals: (dailyMinutes: 30, weeklyMinutes: 180, monthlyMinutes: 600),
    days: const <ReadingDay>[],
    insights: null,
  );

  @override
  Future<bool> recordReading(ReadingSession session) async => true;

  @override
  Future<void> setReadingGoals(ReadingGoals goals) async {}

  @override
  Future<void> clearReadingStatistics() async {}
}

ChapterInfo _ch(int i, {bool read = false}) => (
  title: 'Chapter ${i + 1}',
  wasRead: read,
  available: true,
  bookmarked: false,
  addedAt: 0,
  uploadedAtMs: null,
);

void main() {
  test('nextChapterIndices returns bounded slices from startIndex', () {
    final rows = [for (var i = 0; i < 8; i++) _ch(i)];
    expect(nextChapterIndices(rows, startIndex: 2, count: 1), [2]);
    expect(nextChapterIndices(rows, startIndex: 2, count: 5), [2, 3, 4, 5, 6]);
    expect(nextChapterIndices(rows, startIndex: 6, count: 10), [6, 7]);
    expect(nextChapterIndices(const [], startIndex: 0, count: 5), isEmpty);
  });

  testWidgets(
    'chapterDownloads sheet exposes Next 1/5/10 presets from startIndex',
    (tester) async {
      final rows = [for (var i = 0; i < 13; i++) _ch(i)];
      List<int>? picked;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  picked = await chapterDownloads(context, rows, startIndex: 3);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Next 1 chapter'), findsOneWidget);
      expect(find.text('Next 5 chapters'), findsOneWidget);
      expect(find.text('Next 10 chapters'), findsOneWidget);

      await tester.tap(find.text('Next 5 chapters'));
      await tester.pumpAndSettle();
      expect(picked, [3, 4, 5, 6, 7]);

      // The final preset displays the actual number left in source order.
      rows.removeLast();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Next 10 chapters'), findsNothing);
      expect(find.text('Next 9 chapters'), findsOneWidget);
      await tester.ensureVisible(find.text('Next 9 chapters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next 9 chapters'));
      await tester.pumpAndSettle();
      expect(picked, [3, 4, 5, 6, 7, 8, 9, 10, 11]);
    },
  );

  testWidgets('BookPage exposes Jump to first unread button', (tester) async {
    final library = PreviewLibrary(empty: true);
    final book = await library.saveBook('حديقة 12 — North', 'Ada', [
      (title: 'Chapter 1', text: 'One.'),
      (title: 'Chapter 2', text: 'Two.'),
      (title: 'Chapter 3', text: 'Three.'),
    ]);
    await library.changeChapters(book.id, [0], read: true);
    final downloads = createDownloads(library);
    addTearDown(downloads.dispose);
    SharedPreferences.setMockInitialValues({});
    final settings = ReadingPreferences(await SharedPreferences.getInstance());

    await tester.pumpWidget(
      DownloadScope(
        downloads: downloads,
        child: ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: BookPage(book: book, library: library, settings: settings),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    TextDirection titleDirection(Finder title) =>
        tester.widget<Text>(title).textDirection ??
        Directionality.of(tester.element(title));

    expect(titleDirection(find.text(book.title)), TextDirection.rtl);
    final jump = find.byTooltip('Jump to first unread');
    expect(jump, findsOneWidget);
    await tester.ensureVisible(jump);
    await tester.pumpAndSettle();
    expect(jump.hitTestable(), findsOneWidget);
    await tester.tap(jump);
    await tester.pumpAndSettle();
    expect(tester.widget<ChapterList>(find.byType(ChapterList)).anchor, 1);
    expect(find.text('Chapter 2').hitTestable(), findsOneWidget);
    final pinned = find.descendant(
      of: find.byType(AppBar),
      matching: find.text(book.title),
    );
    expect(titleDirection(pinned), TextDirection.rtl);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ReadingHub displays Daily average (including 0 active days) and Preferred reading speed',
    (tester) async {
      Future<void> expectMetric(String label, String value) async {
        final caption = find.text(label);
        await revealHub(tester, caption);
        expect(caption, findsOneWidget);
        final row = find
            .ancestor(of: caption, matching: find.byType(MergeSemantics))
            .first;
        expect(
          find.descendant(of: row, matching: find.text(value)),
          findsOneWidget,
        );
      }

      SharedPreferences.setMockInitialValues({});
      final settings = ReadingPreferences(
        await SharedPreferences.getInstance(),
      );
      await settings.saveReaderOptions(
        const ReaderOptions(readingSpeedWpm: 300),
      );

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: ReadingHub(
              repository: _FakeStats(totalSeconds: 1800, activeDays: 3),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectMetric('Preferred reading speed', '300 WPM');
      await expectMetric('Per active day', '10m');

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: const Size(320, 680),
                textScaler: const TextScaler.linear(2),
              ),
              child: child!,
            ),
            home: ReadingHub(
              key: const ValueKey('zero'),
              repository: _FakeStats(totalSeconds: 0, activeDays: 0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(ReadingHub)).l10n;
      expect(labels.locale.languageCode, 'ar');
      await expectMetric(
        labels.insightPreferredSpeed,
        labels.optionsWpmValue(300),
      );
      await expectMetric(labels.insightPerDay, labels.insightDuration(0));
      expect(tester.takeException(), isNull);
    },
  );
}
