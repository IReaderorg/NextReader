import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_health_sheet.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_comparison.dart';
import 'package:nextreader/features/sources/presentation/source_comparison_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../chapters/fixtures.dart';

const _health = ChapterHealthReport(
  totalChapters: 3,
  scannedChapters: 2,
  missingOffline: 1,
  issues: [
    ChapterHealthIssue(
      index: 1,
      title: 'Broken Chapter',
      reason: ChapterIssueReason.errorPage,
      canRepair: true,
    ),
  ],
);

final class _HealthLibrary extends ChapterLibrary {
  final scans = <int>[];
  int reads = 0;
  bool failScan = false;
  Completer<ChapterHealthReport>? pending;
  void Function(int, int)? progress;
  bool Function()? cancelled;

  @override
  Future<Chapter> read(int id, int chapter) {
    reads++;
    return super.read(id, chapter);
  }

  @override
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    scans.add(id);
    progress = onProgress;
    this.cancelled = cancelled;
    if (failScan) throw StateError('Private storage error');
    return pending?.future ?? _health;
  }
}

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

Widget _sheet(
  _HealthLibrary library, {
  int id = 41,
  ValueChanged<int>? onOpen,
  Future<void> Function(List<int>)? onRepair,
  bool compact = false,
  Locale? locale,
}) => MaterialApp(
  locale: locale,
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: locale == null ? null : AppStrings.delegates,
  theme: compact ? ThemeData.dark() : null,
  builder: !compact
      ? null
      : (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
  home: Scaffold(
    body: ChapterHealthSheet(
      library: library,
      bookId: id,
      bookTitle: 'Harbor',
      onOpenChapter: onOpen ?? (_) {},
      onRepair: onRepair,
    ),
  ),
);

String? Function() _captureClipboard(WidgetTester tester) {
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
  return () => copied;
}

void main() {
  testWidgets('chapter health renders and copies a Spanish report', (
    tester,
  ) async {
    final clipboard = _captureClipboard(tester);
    final library = _HealthLibrary();
    await tester.pumpWidget(
      _sheet(library, locale: const Locale('es'), onRepair: (_) async {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('Estado de los capítulos'), findsOneWidget);
    expect(find.text('Sin descargar: 1'), findsOneWidget);
    expect(find.text('Volver a descargar 1'), findsOneWidget);
    expect(find.textContaining('Página de error'), findsOneWidget);
    await tester.tap(find.byTooltip('Copiar informe'));
    await tester.pumpAndSettle();
    final copied = clipboard();
    expect(copied, contains('Informe del estado de los capítulos — Harbor'));
    expect(copied, contains('Broken Chapter: Página de error'));
    expect(copied, contains('Sin descargar: 1'));
    expect(copied, isNot(contains('Error page')));
    expect(find.text('Copiado'), findsOneWidget);
    expect(library.scans, [41]);
  });

  testWidgets(
    'changing locale translates existing findings without a new scan',
    (tester) async {
      final clipboard = _captureClipboard(tester);
      final library = _HealthLibrary()
        ..pending = (Completer<ChapterHealthReport>()
          ..complete(
            ChapterHealthReport(
              totalChapters: ChapterIssueReason.values.length,
              scannedChapters: ChapterIssueReason.values.length,
              missingOffline: 0,
              issues: [
                for (final reason in ChapterIssueReason.values)
                  ChapterHealthIssue(
                    index: reason.index,
                    title: r'Chapter {0} $1',
                    reason: reason,
                    canRepair: false,
                    wordCount: 1,
                    characterCount: 4,
                    replacementCount: 1234,
                  ),
              ],
            ),
          ));
      await tester.pumpWidget(_sheet(library, locale: const Locale('en')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Copy report'));
      await tester.pumpAndSettle();
      expect(clipboard(), contains('1 word (4 characters)'));
      expect(clipboard(), contains('1,234 corrupted replacement characters'));
      await tester.pumpWidget(_sheet(library, locale: const Locale('fa')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('کپی گزارش'));
      await tester.pumpAndSettle();
      expect(library.scans, [41]);
      final report = clipboard();
      expect(report, contains(r'Chapter {0} $1'));
      expect(report, contains('۱ واژه (۴ نویسه)'));
      expect(report, contains('۱٬۲۳۴ نویسه'));
      expect(report, contains('فصل متن خواندنی ندارد'));
      expect(report, contains('خواندن داده‌های آفلاین فصل ممکن نشد'));
      expect(report, contains('صفحهٔ خطا'));
      expect(report, contains('برچسب‌های پردازش‌نشدهٔ HTML'));
      expect(report, isNot(contains('Garbled text')));
    },
  );

  testWidgets('narrow RTL chapter health handles an empty offline library', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final library = _HealthLibrary()
      ..pending = (Completer<ChapterHealthReport>()
        ..complete(
          const ChapterHealthReport(
            totalChapters: 20,
            scannedChapters: 0,
            missingOffline: 20,
            issues: [],
          ),
        ));
    await tester.pumpWidget(
      _sheet(library, compact: true, locale: const Locale('ar')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('لم تُنزّل أي فصول بعد'), findsOneWidget);
    final strings = tester.element(find.byType(ChapterHealthSheet)).l10n;
    expect(
      find.text('غير منزّلة: ${strings.formatNumber(20)}'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Spanish repair failure stays actionable at large text sizes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    await tester.pumpWidget(
      _sheet(
        _HealthLibrary(),
        locale: const Locale('es'),
        compact: true,
        onRepair: (_) async {
          attempts++;
          if (attempts == 1) throw StateError('Private queue error');
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Volver a descargar 1'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('No se pudieron poner los capítulos en cola'),
      findsOneWidget,
    );
    expect(find.textContaining('Private queue'), findsNothing);
    // The floating error message can cover the footer at a large text scale.
    await tester.pump(tester.widget<SnackBar>(find.byType(SnackBar)).duration);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(find.text('Volver a descargar 1'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Check chapter health requests one scan without reading bodies', (
    tester,
  ) async {
    final library = _HealthLibrary();
    final book = await library.saveBook('Harbor', 'Ada', [
      (title: 'First', text: 'First offline chapter'),
      (title: 'Second', text: 'Second offline chapter'),
      (title: 'Third', text: ''),
    ]);
    await openBook(tester, library, book);
    await press(tester, find.byTooltip('Book actions'));
    await press(tester, find.text('Check chapter health'));
    expect(library.scans, [book.id]);
    expect(library.reads, 0);
    expect(find.text('Not downloaded: 1'), findsOneWidget);
    expect(find.text('#2 · Broken Chapter'), findsOneWidget);
    await press(tester, find.text('Close'));
    expect(find.byType(ChapterHealthSheet), findsNothing);
  });

  testWidgets('Cancel stops the scan before the modal finishes closing', (
    tester,
  ) async {
    final pending = Completer<ChapterHealthReport>();
    final library = _HealthLibrary()..pending = pending;
    final book = await library.saveBook('Harbor', 'Ada', [
      (title: 'First', text: 'Offline'),
    ]);
    await openBook(tester, library, book);
    await press(tester, find.byTooltip('Book actions'));
    await tester.tap(find.text('Check chapter health'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(library.cancelled!(), isFalse);
    await tester.tap(find.text('Cancel'));
    expect(library.cancelled!(), isTrue);
    pending.complete(_health);
    await tester.pumpAndSettle();
    expect(find.byType(ChapterHealthSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard retry works at 320 px with large text and RTL', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final library = _HealthLibrary()..failScan = true;
    await tester.pumpWidget(
      _sheet(library, compact: true, onRepair: (_) async {}),
    );
    await tester.pumpAndSettle();
    library.failScan = false;
    Focus.of(tester.element(find.text('Retry'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(library.scans, [41, 41]);
    expect(find.text('Re-download 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('report keeps repair indices and offline counts', () {
    expect(_health.healthyChapters, 1);
    expect(_health.repairableIndices, [1]);
    expect(_health.missingOffline, 1);
    expect(_health.issues.single.kind, ChapterIssueKind.errorPage);
  });

  testWidgets('ChapterHealthSheet displays issues and triggers repair', (
    tester,
  ) async {
    List<int>? repaired;
    final library = _HealthLibrary();
    await tester.pumpWidget(
      _sheet(library, onRepair: (indices) async => repaired = indices),
    );
    await tester.pumpAndSettle();
    expect(find.text('Healthy: 1'), findsOneWidget);
    expect(find.text('Issues: 1'), findsOneWidget);
    expect(find.text('#2 · Broken Chapter'), findsOneWidget);
    expect(find.byTooltip('Copy report'), findsOneWidget);
    await tester.tap(find.text('Re-download 1'));
    await tester.pumpAndSettle();
    expect(repaired, [1]);
    expect(library.scans, [41]);
    expect(library.reads, 0);
  });

  testWidgets('opening an issue uses the original chapter ordinal', (
    tester,
  ) async {
    int? opened;
    await tester.pumpWidget(
      _sheet(_HealthLibrary(), onOpen: (i) => opened = i),
    );
    await tester.pumpAndSettle();
    expect(find.text('Re-download 1'), findsNothing);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('progress stops and a late failure is ignored after disposal', (
    tester,
  ) async {
    final pending = Completer<ChapterHealthReport>();
    final library = _HealthLibrary()..pending = pending;
    await tester.pumpWidget(_sheet(library));
    expect(find.text('Checking chapters…'), findsOneWidget);
    expect(library.cancelled!(), isFalse);
    library.progress!(5, 10);
    await tester.pump();
    expect(find.text('Scanned 5 of 10 downloaded chapters…'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(library.cancelled!(), isTrue);
    library.progress!(6, 10);
    pending.completeError(StateError('Late error'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching books discards a stale scan and its progress', (
    tester,
  ) async {
    final pending = Completer<ChapterHealthReport>();
    final library = _HealthLibrary()..pending = pending;
    await tester.pumpWidget(_sheet(library));
    final staleProgress = library.progress!;
    final staleCancelled = library.cancelled!;
    library.pending = null;
    await tester.pumpWidget(_sheet(library, id: 42));
    expect(staleCancelled(), isTrue);
    staleProgress(15, 25);
    pending.complete(
      const ChapterHealthReport(
        totalChapters: 0,
        scannedChapters: 0,
        missingOffline: 0,
        issues: [],
      ),
    );
    await tester.pumpAndSettle();
    expect(library.scans, [41, 42]);
    expect(find.text('#2 · Broken Chapter'), findsOneWidget);
    expect(find.textContaining('Scanned 15'), findsNothing);
  });

  testWidgets('failure can be retried without leaking engine details', (
    tester,
  ) async {
    final library = _HealthLibrary()..failScan = true;
    await tester.pumpWidget(_sheet(library));
    await tester.pumpAndSettle();
    expect(find.text('Could not check downloaded chapters.'), findsOneWidget);
    expect(find.textContaining('Private storage'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    library.failScan = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(library.scans, [41, 41]);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Issues: 1'), findsOneWidget);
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
