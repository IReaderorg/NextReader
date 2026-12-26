import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_health_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../chapters/fixtures.dart';

const _copy =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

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
      repairToken: _copy,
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

Widget _sheet(
  _HealthLibrary library, {
  int id = 41,
  ValueChanged<int>? onOpen,
  Future<void> Function(List<ChapterHealthRepair>)? onRepair,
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

Future<void> _confirmRepair(WidgetTester tester, {bool retry = false}) async {
  final dialog = find.byType(AlertDialog);
  final labels = tester.element(dialog).l10n;
  expect(
    find.descendant(
      of: dialog,
      matching: find.text(labels.healthChapterTitle(2, 'Broken Chapter')),
    ),
    findsOneWidget,
  );
  expect(find.textContaining(labels.bookFlowRepairWarning), findsOneWidget);
  final action = find.descendant(
    of: dialog,
    matching: find.text(retry ? labels.retry : labels.healthRepair(1)),
  );
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action);
  await tester.pumpAndSettle();
}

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
  testWidgets('a short Spanish review keeps issues and repair reachable', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 420);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    final queued = <List<ChapterHealthRepair>>[];
    final context = tester.element(find.byType(Scaffold));
    final labels = context.l10n;
    unawaited(
      sheet<void>(
        context,
        ChapterHealthSheet(
          library: _HealthLibrary(),
          bookId: 41,
          bookTitle: 'Harbor',
          onOpenChapter: (_) {},
          onRepair: (copies) async => queued.add(copies),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final scroll = find.descendant(
      of: find.byType(ChapterHealthSheet),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text(labels.open),
      80,
      scrollable: scroll.first,
    );
    await tester.pumpAndSettle();
    final repair = find.text(labels.healthRepair(1));
    expect(repair.hitTestable(), findsOneWidget);
    await tester.tap(repair);
    await tester.pumpAndSettle();
    expect(queued, isEmpty);
    await _confirmRepair(tester);
    expect(queued.single, _health.repairs);
    expect(find.byType(ChapterHealthSheet), findsNothing);
  });

  for (final stale in [false, true]) {
    testWidgets(
      'Escape during repair ignores ${stale ? 'a stale reply' : 'a late success'}',
      (tester) async {
        const book = Key('book-page');
        final pending = Completer<void>();
        final library = _HealthLibrary();
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final navigator = Navigator.of(tester.element(find.byType(Scaffold)));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(builder: (_) => const Scaffold(key: book)),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byKey(book));
        final labels = context.l10n;
        unawaited(
          sheet<void>(
            context,
            ChapterHealthSheet(
              library: library,
              bookId: 41,
              bookTitle: 'Harbor',
              onOpenChapter: (_) {},
              onRepair: (_) => pending.future,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(labels.healthRepair(1)));
        await tester.pumpAndSettle();
        await _confirmRepair(tester);
        expect(find.text(labels.healthRepairing), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        // Complete while the dismissed sheet is still animating out.
        expect(find.byType(ChapterHealthSheet), findsOneWidget);
        expect(ModalRoute.of(context)!.isCurrent, isTrue);
        if (stale) {
          pending.completeError(const DownloadException(DownloadIssue.stale));
        } else {
          pending.complete();
        }
        await tester.pumpAndSettle();
        expect(find.byType(ChapterHealthSheet), findsNothing);
        expect(find.byKey(book), findsOneWidget);
        expect(library.scans, [41]);
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  }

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
    expect(copied, isNot(contains(_copy)));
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
    final strings = tester.element(find.byType(ChapterHealthSheet)).l10n;
    expect(
      find.text('غير منزّلة: ${strings.formatNumber(20)}'),
      findsOneWidget,
    );
    final empty = find.textContaining('لم تُنزّل أي فصول بعد');
    await tester.scrollUntilVisible(empty, 80);
    await tester.pumpAndSettle();
    expect(empty, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('older reports remain readable without offering unsafe repair', (
    tester,
  ) async {
    final library = _HealthLibrary()
      ..pending = (Completer<ChapterHealthReport>()
        ..complete(
          const ChapterHealthReport(
            totalChapters: 1,
            scannedChapters: 1,
            missingOffline: 0,
            issues: [
              ChapterHealthIssue(
                index: 0,
                title: 'Offline',
                reason: ChapterIssueReason.empty,
                canRepair: true,
              ),
            ],
          ),
        ));
    await tester.pumpWidget(
      _sheet(library, onRepair: (_) async => fail('missing token')),
    );
    await tester.pumpAndSettle();
    expect(find.text('#1 · Offline'), findsOneWidget);
    expect(find.text('Re-download 1'), findsNothing);
    expect(find.byTooltip('Copy report'), findsOneWidget);
  });

  testWidgets('stale reports rescan before the next request in Spanish', (
    tester,
  ) async {
    final library = _HealthLibrary();
    await tester.pumpWidget(
      _sheet(
        library,
        locale: const Locale('es'),
        onRepair: (_) async =>
            throw const DownloadException(DownloadIssue.stale),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Volver a descargar 1'));
    await tester.pumpAndSettle();
    await _confirmRepair(tester);
    expect(library.scans, [41, 41]);
    expect(find.textContaining('La copia local ha cambiado'), findsOneWidget);
    expect(find.textContaining(_copy), findsNothing);
    expect(find.byType(ChapterHealthSheet), findsOneWidget);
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
    expect(attempts, 0);
    await _confirmRepair(tester);
    expect(attempts, 1);
    expect(
      find.textContaining('No se pudieron poner los capítulos en cola'),
      findsOneWidget,
    );
    expect(find.textContaining('Private queue'), findsNothing);
    await _confirmRepair(tester, retry: true);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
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
    expect(_health.repairs, [(index: 1, token: _copy)]);
    expect(_health.missingOffline, 1);
    expect(_health.issues.single.kind, ChapterIssueKind.errorPage);
  });

  testWidgets('ChapterHealthSheet displays issues and triggers repair', (
    tester,
  ) async {
    List<ChapterHealthRepair>? repaired;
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
    expect(repaired, isNull);
    await _confirmRepair(tester);
    expect(repaired, [(index: 1, token: _copy)]);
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
}
