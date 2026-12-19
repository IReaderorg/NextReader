import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/sources/data/wasm_backend_native.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_comparison.dart';
import 'package:nextreader/features/sources/domain/webview_handoff.dart';
import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:nextreader/features/sources/presentation/source_comparison_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

final _other = Source(
  id: 'other',
  name: 'Other shelf',
  base: Uri.parse('https://other.example/'),
  language: 'en',
  version: 1,
);

SourceComparisonEntry _entry(Source source, int? count) =>
    SourceComparisonEntry(
      source: source,
      book: (
        title: 'Waves',
        author: 'Artist',
        url: source.base.resolve('/tide'),
      ),
      isCurrentSource: source == testSource,
      chapterCount: count,
      latestChapter: count == null ? null : 'Summer',
    );

final class _Comparison implements SourceComparator {
  final queries = <String>[];
  List<Source> selection = [];
  String? current;
  bool Function()? cancelled;
  void Function(int done, int total)? progress;
  Completer<SourceComparisonResult>? pending;
  Object? failure;
  SourceComparisonResult result = SourceComparisonResult(
    entries: [_entry(testSource, 9)],
    unavailable: const [],
  );

  @override
  Future<SourceComparisonResult?> compare({
    required String title,
    required List<Source> sources,
    required String? currentSourceId,
    required bool Function() cancelled,
    required void Function(int done, int total) onProgress,
  }) async {
    queries.add(title);
    selection = sources;
    current = currentSourceId;
    this.cancelled = cancelled;
    progress = onProgress;
    if (failure case final error?) throw error;
    if (pending case final request?) return request.future;
    return result;
  }
}

final class _Verification implements WebViewChallengeBridge {
  final pending = Completer<WebViewChallengeSolution?>();
  int shown = 0;

  @override
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  ) {
    shown++;
    return pending.future;
  }
}

Future<SourceLibrary> _mount(
  WidgetTester tester,
  _Comparison comparison, {
  List<Source>? sources,
  Locale? locale,
  double scale = 1,
  bool fromDetails = false,
}) async {
  final registry = SourceRegistry(Store());
  await registry.install(sources ?? [testSource], null);
  final catalog = TestCatalog();
  final service = SourceLibrary(
    PreviewLibrary(empty: true),
    registry,
    catalog,
    QueueProbe(),
    comparison: comparison,
  );
  addTearDown(service.dispose);
  await tester.pumpWidget(
    DownloadScope(
      downloads: service,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: locale == null ? null : AppStrings.delegates,
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: fromDetails
            ? DetailsPage(
                match: (source: testSource, book: catalog.book),
                onSave: service.save,
              )
            : SourceComparisonPage(
                bookTitle: 'Waves',
                currentChapters: 5,
                currentSourceId: testSource.id,
                onSave: service.save,
              ),
      ),
    ),
  );
  await tester.pump();
  return service;
}

void main() {
  test('an obsolete native challenge never caches a page or cookies', () async {
    final handoff = _Verification();
    final backend = NativeWasmBackend(challengeBridge: handoff);
    var stopped = false;
    final attempt = backend.verifyChallenge(
      testSource.id,
      '$webViewRequiredMarker{"url":"https://novels.example.org/verify"}',
      cancelled: () => stopped,
    );
    expect(handoff.shown, 1);
    stopped = true;
    handoff.pending.complete(
      const WebViewChallengeSolution(
        finalUrl: 'https://novels.example.org/verify',
        html: '<p>verified</p>',
        cookies: [],
      ),
    );
    await attempt;
    await backend.verifyChallenge(testSource.id, '', cancelled: () => stopped);
    expect(handoff.shown, 1);
  });

  test('comparison results share catalog book keys and cover registration', () {
    final covers = <(Source, Uri, Uri)>[];
    final backend = NativeWasmBackend(
      challengeBridge: _Verification(),
      onCover: (source, book, cover) => covers.add((source, book, cover)),
    );
    final book = backend.mapBook(
      testSource,
      key: 'https://novels.example.org/book?a=1',
      title: 'Waves',
      author: null,
      coverUrl: 'https://cdn.example.org/cover.jpg',
    );
    expect(book.author, isEmpty);
    expect(book.url.query, 'a=1');
    expect(covers.single, (
      testSource,
      book.url,
      Uri.parse('https://cdn.example.org/cover.jpg'),
    ));
  });
  testWidgets('empty registry skips the engine and explains setup', (
    tester,
  ) async {
    final comparison = _Comparison();
    await _mount(tester, comparison, sources: []);
    await tester.pumpAndSettle();
    expect(find.text('No sources installed'), findsOneWidget);
    expect(comparison.queries, isEmpty);
  });

  testWidgets(
    'details opens comparison and a match opens the original details route',
    (tester) async {
      final comparison = _Comparison();
      await _mount(tester, comparison, fromDetails: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Compare sources'));
      await tester.pumpAndSettle();
      expect(comparison.queries, ['Waves']);
      expect(comparison.selection, [testSource]);
      expect(comparison.current, testSource.id);
      expect(find.text('Current source'), findsOneWidget);
      expect(find.text('+7 chapters'), findsOneWidget);
      expect(find.textContaining('Summer'), findsOneWidget);
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(find.text('Salt.'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('+7 chapters'), findsOneWidget);
      expect(comparison.queries, hasLength(1));
    },
  );

  testWidgets(
    'keeps the engine order and distinguishes missing counts and failed searches',
    (tester) async {
      final missing = Source(
        id: 'unavailable',
        name: 'Third shelf',
        language: 'en',
        version: 1,
        base: Uri.parse('https://third.example/'),
      );
      final comparison = _Comparison()
        ..result = SourceComparisonResult(
          entries: [_entry(_other, 6), _entry(testSource, null)],
          unavailable: [missing],
        );
      await _mount(tester, comparison, sources: [testSource, _other, missing]);
      await tester.pumpAndSettle();
      expect(find.text('+1 chapter'), findsOneWidget);
      expect(find.text('Could not load the chapter list.'), findsOneWidget);
      expect(find.text('Third shelf'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(_other.name)).dy,
        lessThan(tester.getTopLeft(find.text(testSource.name)).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a replacement query discards late progress and failures', (
    tester,
  ) async {
    final previous = Completer<SourceComparisonResult>();
    final comparison = _Comparison()..pending = previous;
    await _mount(tester, comparison, sources: [testSource, _other]);
    final cancelled = comparison.cancelled!;
    final progress = comparison.progress!;
    progress(1, 2);
    await tester.pump();
    expect(find.text('Checked 1 of 2 sources…'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );
    comparison.pending = null;
    await tester.enterText(find.byType(TextField), '  Waves II  ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(cancelled(), isTrue);
    progress(2, 2);
    previous.completeError(StateError('private source details'));
    await tester.pumpAndSettle();
    expect(comparison.queries, ['Waves', 'Waves II']);
    expect(find.text('+4 chapters'), findsOneWidget);
    expect(find.textContaining('private source'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cancel and disposal discard progress without exposing failed requests',
    (tester) async {
      final first = Completer<SourceComparisonResult>();
      final comparison = _Comparison()..pending = first;
      await _mount(tester, comparison);
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();
      expect(comparison.cancelled!(), isTrue);
      first.complete(comparison.result);
      await tester.pump();
      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text(testSource.name), findsNothing);
      final second = Completer<SourceComparisonResult>();
      comparison.pending = second;
      await tester.tap(find.text('Search again'));
      await tester.pump();
      expect(comparison.cancelled!(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(comparison.cancelled!(), isTrue);
      comparison.progress!(1, 1);
      second.completeError(StateError('late private failure'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a revoked installation clears matches and does not send the query again',
    (tester) async {
      final comparison = _Comparison();
      final service = await _mount(tester, comparison);
      await tester.pumpAndSettle();
      expect(find.text(testSource.name), findsOneWidget);
      await service.registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(find.text(testSource.name), findsNothing);
      expect(comparison.queries, hasLength(1));
      await tester.tap(find.text('Search again'));
      await tester.pumpAndSettle();
      expect(find.text('No sources available'), findsOneWidget);
      expect(comparison.queries, hasLength(1));
    },
  );

  testWidgets(
    'narrow Spanish error, retry and count pluralization never show private diagnostics',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final comparison = _Comparison()
        ..failure = const ComparisonFailure(
          ComparisonIssue.busy,
          'private provider error',
        );
      await _mount(tester, comparison, locale: const Locale('es'), scale: 1.6);
      await tester.pumpAndSettle();
      expect(find.text('Comparar fuentes'), findsOneWidget);
      expect(find.textContaining('Hay otra comparación'), findsOneWidget);
      expect(find.textContaining('private provider error'), findsNothing);
      comparison.failure = null;
      await tester.ensureVisible(find.text('Buscar de nuevo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Buscar de nuevo'));
      await tester.pumpAndSettle();
      expect(find.text('+4 capítulos'), findsOneWidget);
      expect(find.text('Fuente actual'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Arabic large text keeps the title, current badge and delta visible',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final comparison = _Comparison()
        ..result = SourceComparisonResult(
          entries: [_entry(testSource, 4)],
          unavailable: const [],
        );
      await _mount(tester, comparison, locale: const Locale('ar'), scale: 1.6);
      await tester.pumpAndSettle();
      expect(find.text('مقارنة المصادر'), findsOneWidget);
      expect(find.text('المصدر الحالي'), findsOneWidget);
      expect(find.textContaining('−'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byType(TextField))),
        TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
