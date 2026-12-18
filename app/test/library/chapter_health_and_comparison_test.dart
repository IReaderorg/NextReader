import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_health_sheet.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_comparison.dart';
import 'package:nextreader/features/sources/presentation/source_comparison_page.dart';

final class _FakeCatalog implements Catalog {
  _FakeCatalog(this._books, this._details);
  final Map<String, List<RemoteBook>> _books;
  final Map<String, BookDetails> _details;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    return _books[source.id] ?? const [];
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final found = _details['${source.id}:${book.url}'];
    if (found == null) throw const SourceFailure('Details unavailable.');
    return found;
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async => '';
}

Source _source(String id, String name) => Source(
  id: id,
  name: name,
  language: 'en',
  base: Uri.parse('https://$id.example'),
  version: 1,
  canBrowse: true,
  canSearch: true,
  adult: false,
);

ChapterInfo _row(String title, {bool available = true}) =>
    (title: title, bookmarked: false, available: available, wasRead: false);

void main() {
  test('inspectChapterText detects empty, error pages, garbled HTML/UTF-8, and short chapters', () {
    expect(
      inspectChapterText(0, 'Ch 1', '   \n ', canRepair: true)?.kind,
      ChapterIssueKind.empty,
    );
    expect(
      inspectChapterText(
        1,
        'Ch 2',
        'Just a moment... Enable JavaScript and cookies to continue.',
        canRepair: true,
      )?.kind,
      ChapterIssueKind.errorPage,
    );
    expect(
      inspectChapterText(
        2,
        'Ch 3',
        '<!DOCTYPE html><html><body>broken</body></html>',
        canRepair: false,
      )?.kind,
      ChapterIssueKind.garbled,
    );
    expect(
      inspectChapterText(
        3,
        'Ch 4',
        '\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD\uFFFD broken encoding',
        canRepair: true,
      )?.kind,
      ChapterIssueKind.garbled,
    );
    expect(
      inspectChapterText(4, 'Ch 5', 'Too short.', canRepair: true)?.kind,
      ChapterIssueKind.tooShort,
    );
    expect(
      inspectChapterText(
        5,
        'Ch 6',
        'The harbor mist lifted slowly over the breakwater as the morning ferries sounded their horns across the dark winter water and Elena climbed the narrow stone steps toward the lighthouse cupola.',
        canRepair: true,
      ),
      isNull,
    );
  });

  test(
    'scanBookHealth skips un-downloaded chapters and reports repairable issues',
    () async {
      final rows = [
        _row('Chapter 1'),
        _row('Chapter 2'),
        _row('Chapter 3', available: false),
      ];
      final texts = {
        0: 'The harbor mist lifted slowly over the breakwater as the morning ferries sounded their horns across the dark winter water and Elena climbed the narrow stone steps.',
        1: '404 Not Found',
      };

      final report = await scanBookHealth(
        rows: rows,
        mapped: {0, 1, 2},
        read: (i) async => (title: rows[i].title, text: texts[i]!),
      );

      expect(report.totalChapters, 3);
      expect(report.scannedChapters, 2);
      expect(report.healthyChapters, 1);
      expect(report.missingOffline, 1);
      expect(report.issues, hasLength(1));
      expect(report.issues.single.kind, ChapterIssueKind.errorPage);
      expect(report.repairableIndices, [1]);
      expect(report.formatSummary('Harbor'), contains('Chapter 2: Error page'));
    },
  );

  testWidgets('ChapterHealthSheet displays issues and triggers repair', (
    tester,
  ) async {
    List<int>? repaired;
    final rows = [_row('Good Chapter'), _row('Broken Chapter')];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChapterHealthSheet(
            bookTitle: 'Harbor',
            rows: rows,
            mapped: {0, 1},
            readChapter: (i) async => (
              title: rows[i].title,
              text: i == 0
                  ? 'A full chapter with plenty of words so the health checker recognizes it as healthy novel text without any errors or truncation.'
                  : '502 Bad Gateway',
            ),
            onOpenChapter: (_) {},
            onRepair: (indices) async => repaired = indices,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Healthy: 1'), findsOneWidget);
    expect(find.text('Issues: 1'), findsOneWidget);
    expect(find.text('#2 · Broken Chapter'), findsOneWidget);
    expect(find.text('Re-download 1'), findsOneWidget);

    await tester.tap(find.text('Re-download 1'));
    await tester.pumpAndSettle();
    expect(repaired, [1]);
  });

  test('compareBookAcrossSources ranks sources by chapter count and title similarity', () async {
    final s1 = _source('alpha', 'Alpha Novels');
    final s2 = _source('beta', 'Beta Reads');
    final RemoteBook b1 = (
      title: 'Lanterns of the Harbor',
      author: 'M. Vale',
      url: Uri.parse('https://alpha.example/book/1'),
    );
    final RemoteBook b2 = (
      title: 'Lanterns of the Harbor',
      author: 'M. Vale',
      url: Uri.parse('https://beta.example/book/9'),
    );
    final catalog = _FakeCatalog(
      {
        'alpha': [b1],
        'beta': [b2],
      },
      {
        'alpha:${b1.url}': (
          book: b1,
          summary: '',
          chapters: [
            for (var i = 1; i <= 5; i++)
              (
                title: 'Chapter $i',
                url: Uri.parse('https://alpha.example/c/$i'),
              ),
          ],
        ),
        'beta:${b2.url}': (
          book: b2,
          summary: '',
          chapters: [
            for (var i = 1; i <= 12; i++)
              (
                title: 'Chapter $i',
                url: Uri.parse('https://beta.example/c/$i'),
              ),
          ],
        ),
      },
    );

    final result = await compareBookAcrossSources(
      title: 'Lanterns of the Harbor',
      sources: [s1, s2],
      catalog: catalog,
      currentSourceId: 'alpha',
    );

    expect(result.entries, hasLength(2));
    expect(result.entries.first.source.id, 'beta');
    expect(result.entries.first.chapterCount, 12);
    expect(result.entries.first.latestChapter, 'Chapter 12');
    expect(result.entries.last.isCurrentSource, isTrue);
  });

  testWidgets(
    'SourceComparisonPage shows empty state with zero sources and delta badges when matched',
    (tester) async {
      final catalog = _FakeCatalog(const {}, const {});
      await tester.pumpWidget(
        MaterialApp(
          home: SourceComparisonPage(
            key: const ValueKey('empty'),
            bookTitle: 'Lanterns',
            currentChapters: 5,
            sources: const [],
            catalog: catalog,
            onSave: (_, _, _) async => throw UnimplementedError(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No sources installed'), findsOneWidget);

      final s1 = _source('beta', 'Beta Reads');
      final RemoteBook b1 = (
        title: 'Lanterns',
        author: 'M. Vale',
        url: Uri.parse('https://beta.example/book/1'),
      );
      final populated = _FakeCatalog(
        {
          'beta': [b1],
        },
        {
          'beta:${b1.url}': (
            book: b1,
            summary: '',
            chapters: [
              for (var i = 1; i <= 9; i++)
                (title: 'Ch $i', url: Uri.parse('https://beta.example/c/$i')),
            ],
          ),
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SourceComparisonPage(
            key: const ValueKey('populated'),
            bookTitle: 'Lanterns',
            currentChapters: 5,
            sources: [s1],
            catalog: populated,
            onSave: (_, _, _) async => throw UnimplementedError(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Beta Reads'), findsOneWidget);
      expect(find.text('+4 chapters'), findsOneWidget);
    },
  );
}
