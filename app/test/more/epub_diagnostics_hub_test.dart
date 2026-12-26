import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/backup_page.dart';
import 'package:nextreader/features/library/presentation/epub_transfer_sheet.dart';
import 'package:nextreader/features/more/presentation/diagnostics_page.dart';
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/statistics/data/quotes_store.dart';
import 'package:nextreader/features/statistics/domain/quotes.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../statistics/statistics_fixture.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (available, summary) in [
    (0, 'No hay capítulos sin conexión'),
    (1, '1 capítulo · Sin conexión'),
  ]) {
    testWidgets('a one-chapter export shows $summary', (tester) async {
      const book = Book(id: 1, title: 'Río', author: 'A. Sol', count: 1);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEpubExportSheet(
                  context,
                  book: book,
                  availableChapters: available,
                ),
                child: const Text('EPUB'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('EPUB'));
      await tester.pumpAndSettle();
      expect(find.text(summary), findsOneWidget);
    });
  }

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
      expect(find.text('7 of 10 chapters available offline'), findsOneWidget);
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
      expect(find.text('10 chapters · Offline'), findsOneWidget);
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
    expect(find.widgetWithText(Chip, 'Omnira .nrb'), findsOneWidget);
    expect(find.text('NextReader .nrb'), findsNothing);
  });

  testWidgets(
    'Diagnostics distinguishes preview data from an integrity or update check',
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
      expect(find.textContaining('Healthy ·'), findsNothing);
      expect(
        find.textContaining(
          'SQLite quick check and library relationship checks passed.',
        ),
        findsNothing,
      );

      await tester.scrollUntilVisible(
        find.text('This build has no online update feed.'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Check for updates'), findsNothing);
      expect(find.textContaining('Up to date · Omnira'), findsNothing);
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

  testWidgets(
    'ReadingHub displays Reading Buddy, mix chart, and QuotesPage exports quote card',
    (tester) async {
      final quotes = MemoryQuoteStore(
        exportFixture: const (
          plain: 'Fixture',
          markdown: '> Fixture',
          svg: '<svg/>',
        ),
      );
      await quotes.save(
        const SavedQuote(
          text: 'Lanterns glowed over the tide.',
          bookTitle: 'Harbor',
          author: 'E. Vance',
          style: QuoteStyle.sepia,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingHub(
            repository: StatisticsFixture(snapshot: earnedProfile),
            quotes: quotes,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Reading Buddy:'), findsOneWidget);
      expect(find.textContaining('4-day streak'), findsOneWidget);
      expect(find.textContaining('720 XP'), findsOneWidget);
      expect(
        find.widgetWithText(Chip, 'Level 3 · Chapter Scholar'),
        findsOneWidget,
      );
      await revealHub(tester, find.text('Reading & listening mix'));
      expect(find.text('Reading & listening mix'), findsOneWidget);
      expect(find.textContaining('Reading 50%'), findsOneWidget);
      expect(find.textContaining('Listening 50%'), findsOneWidget);

      await revealHub(tester, find.text('Open'));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(PopupMenuButton<VoidCallback>).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(PopupMenuItem<VoidCallback>, 'Export quote card'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Export quote card'), findsOneWidget);
      expect(find.text('Copy Markdown blockquote'), findsOneWidget);
      expect(find.text('Copy styled SVG card'), findsOneWidget);
    },
  );
}
