import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/reader/presentation/reader_lifecycle.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/reader/presentation/source_illustrated_action.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/presentation/privacy_gate.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_illustrations.dart';
import 'package:omnira/features/sources/presentation/shared.dart'
    show SourceIssueLabel;
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVerifier, TestVault;
import '../sources/fixtures.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _GatedIllustratedBackend extends Store
    implements IllustratedSource, IllustratedLookup {
  Completer<void>? gate;
  final plans = <String>[];
  final reads = <String>[];
  final List<SourceIssue> failNextReads = [];
  int pageWidth = 1;
  int pageHeight = 1;

  @override
  Future<List<IllustratedChapter>> illustratedChapters(
    Source source,
    Uri book,
  ) async => const [];

  @override
  Future<IllustratedIndex> illustratedIndex(Source source, Uri book) async => (
    chapters: const <IllustratedChapter>[],
    origins: [source.base.origin],
    token: 'review-token',
  );

  @override
  IllustratedRequest<IllustratedIndex> resolveIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex review, {
    required bool Function() approved,
  }) => (
    result: () async {
      final pending = gate;
      if (pending != null) {
        gate = null;
        await pending.future;
      }
      if (!approved()) throw const SourceFailure(SourceIssue.cancelled);
      return (
        chapters: const <IllustratedChapter>[
          (key: 'ch-1', title: 'Chapter 1', direction: 'vertical'),
        ],
        origins: review.origins,
        token: 'session-token',
      );
    }(),
    cancel: () async {},
  );

  @override
  IllustratedRequest<IllustratedPlan> resolveIllustratedPlan(
    Source source,
    Uri book,
    IllustratedIndex index,
    String chapterKey, {
    required bool Function() approved,
  }) => (
    result: () async {
      plans.add(chapterKey);
      return (
        chapter: (key: chapterKey, title: 'Chapter 1', direction: 'vertical'),
        pages: <IllustratedPage>[
          (
            id: 'page-1',
            key: 'pos-1',
            width: pageWidth,
            height: pageHeight,
            alt: null,
            beforeText: const <String>[],
            afterText: const <String>[],
          ),
        ],
        origins: index.origins,
        download: null,
        textOmitted: false,
      );
    }(),
    cancel: () async {},
  );

  @override
  Future<IllustratedPlan> illustratedPlan(
    Source source,
    Uri book,
    String chapterKey,
  ) => throw UnimplementedError();

  @override
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapterKey,
    String pageId, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  }) async {
    reads.add(chapterKey);
    if (failNextReads.isNotEmpty) {
      throw SourceFailure(failNextReads.removeAt(0));
    }
    return Uint8List.fromList(_png);
  }

  @override
  Future<void> closeIllustratedPlan(
    Source source,
    Uri book,
    IllustratedPlan plan,
  ) async {}

  @override
  Future<void> closeIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex index,
  ) async {}
}

ResizeImage _stripDecode(WidgetTester tester) {
  // Mira's loading asset is also resized while the first strip frame is pending.
  final strip = find.descendant(
    of: find.byKey(const Key('reader-image-surface')),
    matching: find.byWidgetPredicate((widget) {
      if (widget is! Image) return false;
      final provider = widget.image;
      return provider is ResizeImage && provider.imageProvider is MemoryImage;
    }, description: 'resized in-memory strip'),
  );
  expect(strip, findsOneWidget);
  final resized = tester.widget<Image>(strip).image as ResizeImage;
  expect(resized.policy, ResizeImagePolicy.fit);
  return resized;
}

void main() {
  test('isReaderForegroundState stays active across focus loss and only stops on detached', () {
    for (final state in const [
      null,
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      expect(isReaderForegroundState(state, isWeb: false), isTrue);
      expect(isReaderForegroundState(state, isWeb: true), isTrue);
    }

    expect(
      isReaderForegroundState(AppLifecycleState.detached, isWeb: false),
      isFalse,
    );
    expect(
      isReaderForegroundState(AppLifecycleState.detached, isWeb: true),
      isFalse,
    );
  });

  Future<
    ({
      Book book,
      List<ChapterInfo> rows,
      PreviewLibrary library,
      SourceLibrary downloads,
      TestCatalog catalog,
      ReadingPreferences settings,
    })
  >
  linkedSetup(WidgetTester tester) async {
    final library = PreviewLibrary(empty: true);
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final catalog = TestCatalog();
    final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
    addTearDown(downloads.dispose);
    final book = await downloads.save(testSource, catalog.current, const []);
    final rows = await library.contents(book.id);
    final settings = ReadingPreferences(null);
    return (
      book: book,
      rows: rows,
      library: library,
      downloads: downloads,
      catalog: catalog,
      settings: settings,
    );
  }

  testWidgets(
    'ReaderPage opens an online chapter when lifecycleState is null on startup',
    (tester) async {
      tester.binding.resetInternalState();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      expect(WidgetsBinding.instance.lifecycleState, isNull);

      final env = await linkedSetup(tester);
      env.catalog.release.complete();
      await tester.pumpWidget(
        DownloadScope(
          downloads: env.downloads,
          child: ReadingScope(
            preferences: env.settings,
            child: localizedFeature(
              ReaderPage(
                book: env.book,
                library: env.library,
                chapters: env.rows,
                start: 0,
                settings: env.settings,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(ReaderPage)).l10n;
      expect(find.text(s.safeSourceReadTitle), findsNothing);
      expect(find.text(SourceIssue.cancelled.label(s)), findsNothing);
      expect(env.catalog.calls, ['Spring']);
    },
  );

  testWidgets(
    'ReaderPage on web keeps an in-flight chapter open across inactive',
    (tester) async {
      debugReaderIsWeb = true;
      addTearDown(() => debugReaderIsWeb = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      final env = await linkedSetup(tester);
      await tester.pumpWidget(
        DownloadScope(
          downloads: env.downloads,
          child: ReadingScope(
            preferences: env.settings,
            child: localizedFeature(
              ReaderPage(
                book: env.book,
                library: env.library,
                chapters: env.rows,
                start: 0,
                settings: env.settings,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await env.catalog.started.future;

      // Losing window focus on web (`inactive`) must not cancel the visible tab.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      env.catalog.release.complete();
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(ReaderPage)).l10n;
      expect(find.text(s.safeSourceReadTitle), findsNothing);
      expect(find.text(SourceIssue.cancelled.label(s)), findsNothing);
      expect(env.catalog.calls, ['Spring']);
    },
  );

  testWidgets(
    'ReaderPage keeps an in-flight chapter open alive across inactive and hidden',
    (tester) async {
      debugReaderIsWeb = true;
      addTearDown(() => debugReaderIsWeb = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      final env = await linkedSetup(tester);
      await tester.pumpWidget(
        DownloadScope(
          downloads: env.downloads,
          child: ReadingScope(
            preferences: env.settings,
            child: localizedFeature(
              ReaderPage(
                book: env.book,
                library: env.library,
                chapters: env.rows,
                start: 0,
                settings: env.settings,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await env.catalog.started.future;

      // Losing window focus or temporarily hiding must never cancel the load.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      env.catalog.release.complete();
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(ReaderPage)).l10n;
      expect(find.text(s.safeSourceReadTitle), findsNothing);
    },
  );

  testWidgets(
    'IllustratedOnlineReader loads on null startup, survives web inactive, and expires on hidden',
    (tester) async {
      debugReaderIsWeb = true;
      addTearDown(() => debugReaderIsWeb = null);
      tester.binding.resetInternalState();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      final backend = _GatedIllustratedBackend();
      final gate = backend.gate = Completer<void>();
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Transition to web `inactive` while lookup is in flight.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();

      expect(backend.plans, ['ch-1']);
      expect(backend.reads, ['ch-1']);
      expect(find.text(SourceIssue.cancelled.label(s)), findsNothing);

      // Temporarily hiding the window must keep the online reader alive.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text(s.imageReaderAccessExpired), findsNothing);

      // Only app shutdown (`detached`) expires the online reader.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await tester.pumpAndSettle();
      expect(find.text(s.imageReaderAccessExpired), findsOneWidget);
    },
  );

  testWidgets(
    'IllustratedOnlineReader auto-retries transient page failures and stops on permanent errors',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final backend = _GatedIllustratedBackend()
        ..failNextReads.addAll([SourceIssue.network, SourceIssue.timeout]);
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      // Finish route push + async plan open + post-frame _Illustration._check.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      // Online settle delay (70-90ms) + Timer.run(_pump) starts attempt #1.
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump();
      expect(backend.reads, hasLength(1));
      expect(find.text(s.chapterIllustrationUnavailable), findsNothing);

      // Auto-retry #1 fires after 800ms backoff and fails with timeout.
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pump();
      expect(backend.reads, hasLength(2));
      expect(find.text(s.chapterIllustrationUnavailable), findsNothing);

      // Auto-retry #2 fires after 2s backoff and succeeds.
      await tester.pump(const Duration(seconds: 2, milliseconds: 100));
      await tester.pumpAndSettle();
      expect(backend.reads, hasLength(3));
      expect(find.text(s.chapterIllustrationUnavailable), findsNothing);
    },
  );

  testWidgets(
    'IllustratedOnlineReader surfaces manual retry immediately for non-transient errors',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final backend = _GatedIllustratedBackend()
        ..failNextReads.add(SourceIssue.limit);
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      await tester.pumpAndSettle();
      expect(backend.reads, hasLength(1));
      expect(find.text(s.chapterIllustrationUnavailable), findsOneWidget);

      // Manual retry resets and loads the image cleanly.
      await tester.tap(find.text(s.readingFlowRetryImage(1)));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(backend.reads, hasLength(2));
      expect(find.text(s.chapterIllustrationUnavailable), findsNothing);
    },
  );

  testWidgets(
    'vertical webtoon strips decode at full strip height without crushing width',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // Unmeasured online webtoon strip (width: 0, height: 0, like Asura Scans).
      final backend = _GatedIllustratedBackend()
        ..pageWidth = 0
        ..pageHeight = 0;
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      await tester.pumpAndSettle();

      final resized = _stripDecode(tester);
      expect(resized.width, greaterThanOrEqualTo(960));
      expect(resized.height, 16384);
    },
  );

  testWidgets(
    'measured tall webtoon strip keeps native 760x13000 decode target',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final backend = _GatedIllustratedBackend()
        ..pageWidth = 760
        ..pageHeight = 13000;
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      await tester.pumpAndSettle();

      final resized = _stripDecode(tester);
      expect(resized.width, greaterThanOrEqualTo(760));
      expect(resized.height, greaterThanOrEqualTo(13000));
      expect(
        resized.width! * resized.height!,
        lessThanOrEqualTo(16 * 1024 * 1024),
      );
    },
  );

  testWidgets(
    'unprotected PrivacyGate backgrounding and registry reloads do not expire illustrated reader',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final backend = _GatedIllustratedBackend();
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);

      final security = SecurityController(
        AppLock(TestVault(), TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => true,
        supportsDevice: () async => true,
      );
      addTearDown(security.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PrivacyGate(
            controller: security,
            child: DownloadScope(
              downloads: downloads,
              child: localizedFeature(
                Scaffold(
                  body: SourceIllustratedAction.forSource(
                    match: (source: testSource, book: catalog.book),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tester.tap(find.text(s.imageReaderOnline));
      await tester.pumpAndSettle();
      expect(backend.plans, ['ch-1']);
      expect(backend.reads, ['ch-1']);
      expect(find.text(s.imageReaderAccessExpired), findsNothing);

      // Switching apps or losing focus with no app lock enabled must NOT
      // invalidate coverSession or show "Access has ended".
      final beforeSession = security.coverSession;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(security.coverSession, beforeSession);
      expect(find.text(s.imageReaderAccessExpired), findsNothing);

      // A background registry reload producing a fresh Source instance with the
      // same id/sha256 must NOT expire the open reader either.
      final cloned = Source(
        id: testSource.id,
        name: testSource.name,
        base: testSource.base,
        language: testSource.language,
        version: testSource.version,
        origins: testSource.origins,
        coverOrigins: testSource.coverOrigins,
        sha256: testSource.sha256,
        supportedTypes: testSource.supportedTypes,
        adult: testSource.adult,
      );
      await registry.install([cloned], null);
      await tester.pumpAndSettle();
      expect(find.text(s.imageReaderAccessExpired), findsNothing);
    },
  );
}
