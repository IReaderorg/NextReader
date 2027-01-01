import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/source_covers.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/advanced_network_page.dart';
import 'package:omnira/features/sources/presentation/catalog_cover.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/features/sources/presentation/source_settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _UserAgentBackend extends Store
    implements
        WasmSourceBackend,
        SourceUserAgentControls,
        SourceSessionControls,
        SourceBookCacheControls,
        SourceCoverCacheControls,
        SourceUpdateCacheControls {
  static const defaultUa = 'DefaultAgent/1.0';
  String? globalUa;
  final sourceUas = <String, String>{};
  final _settings = <String, List<SourceSetting>>{};
  int cachedBookCount = 3;
  int cachedBookBytes = 12 * 1024;
  int clearCacheCalls = 0;
  int cachedCoverCount = 14;
  int cachedCoverBytes = 256 * 1024;
  int clearCoverCacheCalls = 0;
  int cachedUpdateCount = 1;
  int cachedUpdateBytes = 48 * 1024 * 1024;
  int clearUpdateCacheCalls = 0;

  @override
  Future<String> hostUserAgent() async => globalUa ?? defaultUa;

  @override
  Future<void> clearSession(
    Source source, {
    required bool Function() approved,
  }) async {}

  @override
  Future<BookCacheStats> bookCacheStats({bool clear = false}) async {
    if (clear) {
      clearCacheCalls++;
      cachedBookCount = 0;
      cachedBookBytes = 0;
    }
    return (bookCount: cachedBookCount, totalBytes: cachedBookBytes);
  }

  @override
  Future<CoverCacheStats> coverCacheStats({bool clear = false}) async {
    if (clear) {
      clearCoverCacheCalls++;
      cachedCoverCount = 0;
      cachedCoverBytes = 0;
    }
    return (fileCount: cachedCoverCount, totalBytes: cachedCoverBytes);
  }

  @override
  Future<UpdateCacheStats> updateCacheStats({bool clear = false}) async {
    if (clear) {
      clearUpdateCacheCalls++;
      cachedUpdateCount = 0;
      cachedUpdateBytes = 0;
    }
    return (fileCount: cachedUpdateCount, totalBytes: cachedUpdateBytes);
  }

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async =>
      _settings[sourceId] ?? const [];

  @override
  Future<void> setSetting(String sourceId, String key, String value) async {
    final list = List<SourceSetting>.of(_settings[sourceId] ?? const []);
    list.removeWhere((e) => e.key == key);
    list.add((key: key, value: value));
    _settings[sourceId] = list;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<UserAgentConfig> userAgentConfig({String? sourceId}) async {
    final sourceUa = sourceId == null ? null : sourceUas[sourceId];
    return (
      defaultUserAgent: defaultUa,
      globalUserAgent: globalUa,
      sourceUserAgent: sourceUa,
      effectiveUserAgent: sourceUa ?? globalUa ?? defaultUa,
    );
  }

  @override
  Future<UserAgentConfig> setUserAgent({
    String? sourceId,
    String? userAgent,
  }) async {
    final clean = userAgent?.trim();
    if (sourceId != null) {
      if (clean == null || clean.isEmpty) {
        sourceUas.remove(sourceId);
      } else {
        sourceUas[sourceId] = clean;
      }
    } else {
      globalUa = (clean == null || clean.isEmpty) ? null : clean;
    }
    return userAgentConfig(sourceId: sourceId);
  }
}

class _PersistentProgressiveCatalog extends TestCatalog
    implements ProgressiveCatalog, PersistentBookCache {
  int bookInfoCalls = 0;
  int chapterPageCalls = 0;
  int storeCalls = 0;
  int invalidateCalls = 0;
  final persisted = <Uri, BookDetails>{};

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) => super.details(source, book);

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) => super.read(source, chapter);

  @override
  Future<BookInfoResult> bookInfo(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) async {
    bookInfoCalls++;
    return (
      details: (
        book: book,
        summary: 'Fresh summary',
        genres: const ['Fantasy'],
        publicationStatus: 1,
        chapters: const <RemoteChapter>[],
      ),
      chaptersKey: book.url.toString(),
    );
  }

  @override
  Future<ChapterBatch> chapterPage(
    Source source,
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  }) async {
    chapterPageCalls++;
    return (
      chapters: [
        (
          title: 'Chapter 1',
          url: Uri.parse('https://example.org/book/1/ch-1'),
          uploadedAtMs: null,
        ),
        (
          title: 'Chapter 2',
          url: Uri.parse('https://example.org/book/1/ch-2'),
          uploadedAtMs: null,
        ),
      ],
      hasNext: false,
    );
  }

  @override
  Future<BookDetails?> loadCachedBook(Source source, RemoteBook book) async =>
      persisted[book.url];

  @override
  Future<void> storeCachedBook(Source source, BookDetails details) async {
    storeCalls++;
    persisted[details.book.url] = details;
  }

  @override
  Future<void> invalidateCachedBook(Source source, Uri bookUrl) async {
    invalidateCalls++;
    persisted.remove(bookUrl);
  }
}

void main() {
  testWidgets(
    'SourceSettingsPage edits per-source and global User-Agent overrides and resets',
    (tester) async {
      final backend = _UserAgentBackend();
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SourceSettingsPage(
            source: testSource,
            registry: registry,
            backend: backend,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SourceSettingsPage)).l10n;
      final sourceTile = find.text(s.networkAgentSource);
      await tester.scrollUntilVisible(sourceTile, 200);
      expect(sourceTile, findsOneWidget);
      expect(find.text(s.networkAgentGlobal), findsOneWidget);

      // Edit per-source User-Agent.
      await tester.tap(sourceTile);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'CustomSourceUA/2.0');
      await tester.tap(find.text(s.save));
      await tester.pumpAndSettle();

      expect(backend.sourceUas[testSource.id], 'CustomSourceUA/2.0');
      expect(find.text('CustomSourceUA/2.0'), findsOneWidget);

      // Reset per-source User-Agent back to default.
      await tester.tap(sourceTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.networkAgentReset));
      await tester.pumpAndSettle();
      expect(backend.sourceUas[testSource.id], isNull);

      // Edit global User-Agent.
      await tester.tap(find.text(s.networkAgentGlobal));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'GlobalCustomUA/3.0');
      await tester.tap(find.text(s.save));
      await tester.pumpAndSettle();
      expect(backend.globalUa, 'GlobalCustomUA/3.0');
      expect(find.text('GlobalCustomUA/3.0'), findsOneWidget);
    },
  );

  testWidgets(
    'DetailsPage persists streamed chapters across cold restarts and invalidates on refresh',
    (tester) async {
      final catalog = _PersistentProgressiveCatalog();
      final store = Store();
      final registry = SourceRegistry(store);
      await registry.install([testSource], null);

      final book = (
        title: 'Persistent Epic',
        author: 'Author',
        url: Uri.parse('https://example.org/book/1'),
      );

      Widget buildApp(SourceLibrary downloads) => DownloadScope(
        downloads: downloads,
        child: MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: DetailsPage(
            match: (source: testSource, book: book),
            onSave: (source, details, selection, {existing}) async {},
          ),
        ),
      );

      // Session 1: streams chapters and persists them to durable cache.
      final firstSession = SourceLibrary(
        PreviewLibrary(),
        registry,
        catalog,
        QueueProbe(),
      );
      await tester.pumpWidget(buildApp(firstSession));
      await tester.pumpAndSettle();

      expect(catalog.bookInfoCalls, 1);
      expect(catalog.chapterPageCalls, 1);
      expect(catalog.storeCalls, 1);
      await tester.scrollUntilVisible(find.text('Chapter 1'), 200);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);

      // Session 2: brand new SourceLibrary (empty in-memory cache, simulating app restart).
      final coldRestart = SourceLibrary(
        PreviewLibrary(),
        registry,
        catalog,
        QueueProbe(),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(buildApp(coldRestart));
      await tester.pumpAndSettle();

      // Reopened immediately from persisted book cache with zero new network calls!
      expect(catalog.bookInfoCalls, 1);
      expect(catalog.chapterPageCalls, 1);
      await tester.scrollUntilVisible(find.text('Chapter 1'), 200);
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 2'), findsOneWidget);

      // Manual refresh invalidates persisted cache and re-fetches from network.
      final s = tester.element(find.byType(DetailsPage)).l10n;
      final refresh = find.byTooltip(s.refresh);
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();

      expect(catalog.invalidateCalls, 1);
      expect(catalog.bookInfoCalls, 2);
      expect(catalog.chapterPageCalls, 2);
    },
  );

  testWidgets(
    'AdvancedNetworkPage shows cached book stats and clears them in one tap',
    (tester) async {
      final backend = _UserAgentBackend();
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: AdvancedNetworkPage(registry: registry, backend: backend),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(AdvancedNetworkPage)).l10n;
      expect(find.text(s.networkBookCache), findsOneWidget);
      expect(
        find.text(s.networkBookCacheCount(s.formatNumber(3), '12 KB')),
        findsOneWidget,
      );
      expect(find.text(s.networkCoverCache), findsOneWidget);
      expect(
        find.text(s.networkCoverCacheCount(s.formatNumber(14), '256 KB')),
        findsOneWidget,
      );
      expect(find.text(s.networkUpdateCache), findsOneWidget);
      expect(
        find.text(s.networkUpdateCacheCount(s.formatNumber(1), '48.0 MB')),
        findsOneWidget,
      );

      final clearButtons = find.byTooltip(s.clear);
      expect(clearButtons, findsNWidgets(3));
      await tester.tap(clearButtons.at(0));
      await tester.pumpAndSettle();

      expect(backend.clearCacheCalls, 1);
      expect(find.text(s.networkBookCacheEmpty), findsOneWidget);

      await tester.tap(clearButtons.at(1));
      await tester.pumpAndSettle();

      expect(backend.clearCoverCacheCalls, 1);
      expect(find.text(s.networkCoverCacheEmpty), findsOneWidget);

      await tester.tap(clearButtons.at(2));
      await tester.pumpAndSettle();

      expect(backend.clearUpdateCacheCalls, 1);
      expect(find.text(s.networkUpdateCacheEmpty), findsOneWidget);
    },
  );

  testWidgets(
    'CatalogCover retries a failed cover on tap and on source session refresh',
    (tester) async {
      final png = Uint8List.fromList(<int>[
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        0x00,
        0x00,
        0x00,
        0x0D,
        0x49,
        0x48,
        0x44,
        0x52,
        0x00,
        0x00,
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x01,
        0x08,
        0x06,
        0x00,
        0x00,
        0x00,
        0x1F,
        0x15,
        0xC4,
        0x89,
        0x00,
        0x00,
        0x00,
        0x0A,
        0x49,
        0x44,
        0x41,
        0x54,
        0x78,
        0x9C,
        0x63,
        0x00,
        0x01,
        0x00,
        0x00,
        0x05,
        0x00,
        0x01,
        0x0D,
        0x0A,
        0x2D,
        0xB4,
        0x00,
        0x00,
        0x00,
        0x00,
        0x49,
        0x45,
        0x4E,
        0x44,
        0xAE,
        0x42,
        0x60,
        0x82,
      ]);
      var attempts = 0;
      final store = _FlakyCoverStore(
        onPreview: () async => ++attempts >= 2 ? png : null,
      );
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final covers = SourceCovers((_, _) async => png);
      final bookUrl = testSource.base.resolve('/novel/cover-retry');
      final imageUrl = testSource.base.resolve('/images/cover.png');
      covers.remember(testSource, bookUrl, imageUrl);

      final downloads = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        store,
        covers: covers,
      );
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 120,
                height: 180,
                child: CatalogCover(
                  source: testSource,
                  book: bookUrl,
                  allowTapRetry: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Attempt 1 failed (returned null), so tapping the cover retries!
      expect(attempts, 1);

      await tester.tap(find.byType(CatalogCover));
      await tester.pumpAndSettle();
      expect(attempts, 2);

      // Session change (e.g. after site verification) also reloads the cover.
      covers.sessionChanged(testSource);
      await tester.pumpAndSettle();
      expect(attempts, 3);
    },
  );
}

class _FlakyCoverStore extends QueueProbe implements CoverRenderer {
  _FlakyCoverStore({required this.onPreview});
  final Future<Uint8List?> Function() onPreview;

  @override
  Future<Uint8List?> coverPreview(Source source, Uri image) => onPreview();
}
