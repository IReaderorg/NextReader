import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/features/sources/presentation/source_settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _UserAgentBackend extends Store
    implements WasmSourceBackend, SourceUserAgentControls {
  static const defaultUa = 'DefaultAgent/1.0';
  String? globalUa;
  final sourceUas = <String, String>{};
  final _settings = <String, List<SourceSetting>>{};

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
}
