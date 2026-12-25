import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_diagnostics.dart';
import '../domain/wasm_backend.dart';
import '../domain/webview_handoff.dart';
import 'challenge_bridge.dart';
import 'chapter_preview.dart';
import 'source_errors.dart';

/// Binds the active source session before the browser opens. The operation
/// returned to the caller owns the receipt and can publish one result.
typedef SubmitVerification = Future<void> Function(
  WebViewChallengeSolution page,
);
typedef PrepareVerification = Future<SubmitVerification> Function(
  String sourceId,
  String url,
);

/// External Rust WASM source backend. Native platforms reach the Rust engine
/// through FFI; the web build reaches the same engine through nextreader-server.
final class NativeWasmBackend
    implements
        WasmSourceBackend,
        SourceSessionControls,
        SourceDiagnosticsReader,
        FilteredCatalog,
        QuietChapterCatalog,
        SourceArtwork {
  NativeWasmBackend({
    this.directory,
    this.onCover,
    this.onSessionChanged,
    WebViewChallengeBridge? challengeBridge,
    this._prepareVerification,
  }) : challengeBridge = challengeBridge ?? createChallengeBridge();

  final String? directory;
  final void Function(Source source, Uri book, Uri image)? onCover;
  final void Function(String sourceId)? onSessionChanged;
  final WebViewChallengeBridge challengeBridge;
  final PrepareVerification? _prepareVerification;
  Future<String>? _root;

  Future<String> get sourceDirectory => _dir();

  @override
  Future<String> hostUserAgent() async {
    try {
      await ensureEngine();
      return await api.wasmSourceUserAgent();
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<void> clearSession(
    Source source, {
    required bool Function() approved,
  }) async {
    try {
      final directory = await _dir();
      if (source.sha256.isEmpty || !approved()) {
        throw const SourceFailure(
          SourceIssue.changed,
          operation: SourceOperation.cookies,
        );
      }
      await api.wasmSourceClearSession(
        dir: directory,
        sourceId: source.id,
        expectedSha256: source.sha256,
      );
      onSessionChanged?.call(source.id);
    } catch (error, stack) {
      _fail(SourceOperation.cookies, error, stack);
    }
  }

  @override
  Future<SourceDiagnostics> sourceDiagnostics(String sourceId) async {
    try {
      final report = await api.sourceDiagnostics(
        dir: await _dir(),
        sourceId: sourceId,
      );
      return SourceDiagnostics(
        id: report.id,
        version: report.version,
        language: report.language,
        enabled: report.enabled,
        sha256: report.sha256,
        baseOrigin: report.baseOrigin,
        repositoryOrigin: report.repositoryOrigin,
        localInstall: report.localInstall,
        approvedOrigins: List.unmodifiable(report.approvedOrigins),
        coverOrigins: List.unmodifiable(report.coverOrigins),
      );
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  /// Resume an explicit handoff from a background operation without
  /// transferring cookies or rendered pages to the caller.
  Future<void> verifyChallenge(
    String sourceId,
    String marker, {
    bool Function()? cancelled,
  }) async {
    if (cancelled?.call() == true) return;
    final request = WebViewChallengeRequest.tryParse(marker);
    if (request == null) throw const FormatException();
    await _solveAndCache(sourceId, request, cancelled: cancelled);
  }

  /// Runs a source operation; when the WASM source asks the host for a page that
  /// needs a native WebView (Cloudflare/WAF or JS-rendered), opens the
  /// verification screen, submits the solved page to Rust, and retries.
  Future<T> _withChallenge<T>(
    SourceOperation operation,
    String sourceId,
    Future<T> Function() run, {
    bool Function()? cancelled,
  }) async {
    for (var attempt = 0; ; attempt++) {
      if (cancelled?.call() == true) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      try {
        return await run();
      } catch (error, stack) {
        final request = WebViewChallengeRequest.tryParse(error);
        if (request == null) _fail(operation, error, stack);
        if (attempt >= 3) _fail(SourceOperation.verify, error, stack);
        if (cancelled?.call() == true) {
          throw const SourceFailure(SourceIssue.cancelled);
        }
        await _solveAndCache(sourceId, request, cancelled: cancelled);
      }
    }
  }

  Future<void> _solveAndCache(
    String sourceId,
    WebViewChallengeRequest request, {
    bool Function()? cancelled,
  }) async {
    try {
      // A server without a solver cannot delegate to a browser-only client.
      // Let the unsupported bridge report its localized failure immediately.
      if (challengeBridge is UnsupportedWebViewChallengeBridge) {
        await challengeBridge.solveChallenge(request);
        return;
      }
      final prepare = _prepareVerification ?? _beginVerification;
      final submit = await prepare(sourceId, request.url);
      if (cancelled?.call() == true) return;
      final solution = await challengeBridge.solveChallenge(request);
      // A replacement search or installation can make this handoff obsolete
      // while the native verification screen is open.
      if (cancelled?.call() == true) return;
      if (solution == null) {
        throw const SourceFailure(
          SourceIssue.cancelled,
          operation: SourceOperation.verify,
        );
      }
      await submit(solution);
      if (solution.cookies.isNotEmpty) onSessionChanged?.call(sourceId);
    } catch (error, stack) {
      _fail(SourceOperation.verify, error, stack);
    }
  }

  Future<SubmitVerification> _beginVerification(
    String sourceId,
    String url,
  ) async {
    final dir = await _dir();
    final receipt = await api.wasmSourceBeginWebview(
      dir: dir,
      sourceId: sourceId,
      url: url,
    );
    return (WebViewChallengeSolution solution) =>
        api.wasmSourceCacheWebviewChecked(
          dir: dir,
          sourceId: sourceId,
          url: url,
          finalUrl: solution.finalUrl,
          body: solution.html,
          cookies: [
            for (final c in solution.cookies)
              wire.WasmCookie(
                name: c.name,
                value: c.value,
                domain: c.domain,
                path: c.path,
                secure: c.secure,
              ),
          ],
          receipt: receipt,
        );
  }

  Future<String> _dir() async {
    try {
      return await (_root ??= _open());
    } catch (_) {
      _root = null;
      rethrow;
    }
  }

  Future<String> _open() async {
    await ensureEngine();
    return directory ?? await wasmSourcesDirectory();
  }

  Source _mapSource(wire.WasmInstalledSource row) {
    final origins = List<String>.unmodifiable(row.approvedOrigins);
    final base = Uri.parse(origins.first);
    return Source(
      id: row.id,
      name: row.name,
      base: base,
      language: row.lang,
      version: row.version,
      adult: row.nsfw,
      sha256: row.sha256,
      origins: origins,
      coverOrigins: List<String>.unmodifiable(row.coverOrigins),
      description: row.description,
    );
  }

  InstalledSource _mapInstalled(wire.WasmInstalledSource row) =>
      InstalledSource(
        _mapSource(row),
        row.repositoryUrl == null ? null : Uri.tryParse(row.repositoryUrl!),
        row.enabled,
      );

  Never _fail(SourceOperation operation, Object error, StackTrace stack) =>
      Error.throwWithStackTrace(sourceAdapterFailure(operation, error), stack);

  @override
  Future<List<InstalledSource>> load() async {
    try {
      final rows = await api.wasmListSources(dir: await _dir());
      return [for (final row in rows) _mapInstalled(row)];
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
    }
  }

  @override
  Future<void> save(List<InstalledSource> entries) async {
    // Rust owns persisted source installation state via install/enable/uninstall.
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    try {
      await api.wasmSetSourceEnabled(
        dir: await _dir(),
        sourceId: id,
        enabled: enabled,
      );
    } catch (error, stack) {
      _fail(SourceOperation.enable, error, stack);
    }
  }

  @override
  Future<void> uninstall(String id) async {
    try {
      await api.wasmUninstallSource(dir: await _dir(), sourceId: id);
    } catch (error, stack) {
      _fail(SourceOperation.uninstall, error, stack);
    }
  }

  @override
  Future<Uint8List?> sourceIcon(Source source) async {
    if (source.sha256.isEmpty) return null;
    try {
      return await api.wasmSourceIcon(
        dir: await _dir(),
        sourceId: source.id,
        moduleSha256: source.sha256,
      );
    } catch (error, stack) {
      _fail(SourceOperation.cover, error, stack);
    }
  }

  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) async {
    final iconUrl = entry.iconUrl;
    if (iconUrl == null || iconUrl.isEmpty) return null;
    try {
      return await api.wasmRepositoryIcon(
        dir: await _dir(),
        repositoryUrl: repository.toString(),
        sourceId: entry.id,
        moduleSha256: entry.sha256,
        iconUrl: iconUrl,
      );
    } catch (error, stack) {
      _fail(SourceOperation.repository, error, stack);
    }
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    try {
      final idx = await api.wasmFetchRepositoryIndexForPreview(
        dir: await _dir(),
        url: url.toString(),
      );
      return WasmRepoIndex(
        repoVersion: idx.repoVersion,
        name: idx.name,
        sources: [
          for (final s in idx.sources)
            WasmRepoEntry(
              id: s.id,
              name: s.name,
              language: s.lang,
              version: s.version,
              abi: s.abi,
              adult: s.nsfw,
              origins: List.unmodifiable(s.origins),
              coverOrigins: List.unmodifiable(s.coverOrigins),
              wasmUrl: s.wasmUrl,
              sha256: s.sha256,
              iconUrl: s.iconUrl,
              description: s.description,
            ),
        ],
      );
    } catch (error, stack) {
      _fail(SourceOperation.repository, error, stack);
    }
  }

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) async {
    try {
      await ensureEngine();
      final info = await api.wasmInspectBytes(wasmBytes: bytes);
      return LocalWasmPreview(
        id: info.id,
        name: info.name,
        language: info.lang,
        version: info.version,
        adult: info.nsfw,
        baseUrls: List.unmodifiable(info.baseUrls),
        description: info.description,
        sha256: info.sha256,
        bytes: bytes,
      );
    } catch (error, stack) {
      _fail(SourceOperation.inspect, error, stack);
    }
  }

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    try {
      final installed = await api.wasmInstallFromUrlForSource(
        dir: await _dir(),
        entry: wire.WasmRepoEntry(
          id: entry.id,
          name: entry.name,
          lang: entry.language,
          version: entry.version,
          abi: entry.abi,
          nsfw: entry.adult,
          origins: approvedOrigins,
          coverOrigins: coverOrigins,
          wasmUrl: entry.wasmUrl,
          sha256: entry.sha256,
          iconUrl: entry.iconUrl,
          description: entry.description,
        ),
        repositoryUrl: repository?.toString(),
      );
      return _mapSource(installed);
    } catch (error, stack) {
      _fail(SourceOperation.install, error, stack);
    }
  }

  @override
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  }) async {
    try {
      final installed = await api.wasmInstallFromBytes(
        dir: await _dir(),
        wasmBytes: bytes,
        approvedOrigins: approvedOrigins,
        coverOrigins: coverOrigins,
      );
      return _mapSource(installed);
    } catch (error, stack) {
      _fail(SourceOperation.installLocal, error, stack);
    }
  }

  RemoteBook mapBook(
    Source source, {
    required String key,
    required String title,
    required String? author,
    required String? coverUrl,
  }) {
    final bookUri = Uri.tryParse(key) ?? source.base.resolve(key);
    if (coverUrl != null) {
      final cover = Uri.tryParse(coverUrl);
      if (cover != null) onCover?.call(source, bookUri, cover);
    }
    return (title: title, author: author ?? '', url: bookUri);
  }

  List<RemoteBook> _mapBooks(Source source, wire.WasmBookPage page) => [
    for (final book in page.books)
      mapBook(
        source,
        key: book.key,
        title: book.title,
        author: book.author,
        coverUrl: book.coverUrl,
      ),
  ];

  wire.WasmSourceSelection _selection(Source source) =>
      wire.WasmSourceSelection(
        sourceId: source.id,
        expectedSha256: source.sha256,
        expectedOrigins: source.effectiveOrigins,
        expectedCoverOrigins: source.coverOrigins,
      );

  String _listingId(SourceOrder order) => switch (order) {
    SourceOrder.popular => 'popular',
    SourceOrder.latest => 'latest',
  };

  @override
  Future<List<SourceFilterChoice>> filterChoices(Source source) async {
    try {
      final offered = await api.wasmSourceFilters(
        dir: await _dir(),
        selection: _selection(source),
      );
      return [
        for (final choice in offered)
          (id: choice.id, label: choice.label, options: choice.options),
      ];
    } catch (error, stack) {
      _fail(SourceOperation.browse, error, stack);
    }
  }

  @override
  Future<CatalogPage> browsePage(
    Source source,
    String query,
    int page, {
    SourceOrder? order,
    Map<String, String> choices = const {},
    bool Function()? cancelled,
  }) => _withChallenge(SourceOperation.browse, source.id, () async {
    final dir = await _dir();
    if (cancelled?.call() == true) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    final search = query.trim();
    final listing = _listingId(order ?? SourceOrder.popular);
    final wire.WasmBookPage result;
    if (choices.isNotEmpty) {
      result = await api.wasmSourceFilteredBooks(
        dir: dir,
        selection: _selection(source),
        listingId: search.isEmpty ? listing : null,
        query: search.isEmpty ? null : search,
        page: page,
        filters: [
          for (final entry in choices.entries)
            wire.WasmFilterValue(id: entry.key, value: entry.value),
        ],
      );
    } else if (search.isEmpty) {
      result = await api.wasmSourceBookList(
        dir: dir,
        sourceId: source.id,
        listingId: listing,
        page: page,
      );
    } else {
      result = await api.wasmSourceSearch(
        dir: dir,
        sourceId: source.id,
        query: search,
        page: page,
      );
    }
    if (cancelled?.call() == true) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    return (books: _mapBooks(source, result), hasNext: result.hasNextPage);
  }, cancelled: cancelled);

  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => (await browsePage(source, query, page)).books;

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async => (await browsePage(source, '', page, order: order)).books;

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book,
  ) => _withChallenge(SourceOperation.catalog, source.id, () async {
    final result = await api.wasmSourceCatalog(
      dir: await _dir(),
      sourceId: source.id,
      expectedSha256: source.sha256,
      bookKey: book.url.toString(),
    );
    final info = result.info;
    if (info.coverUrl case final cover?) {
      final image = Uri.tryParse(cover);
      if (image != null) onCover?.call(source, book.url, image);
    }
    return (
      book: (
        title: info.title.isEmpty ? book.title : info.title,
        author: info.author ?? book.author,
        url: book.url,
      ),
      summary: info.description ?? '',
      genres: info.genres.isEmpty ? null : info.genres,
      publicationStatus: result.publicationStatus,
      chapters: <RemoteChapter>[
        for (final chapter in result.chapters)
          (
            title: chapter.title,
            uploadedAtMs: chapter.uploadedAtMs?.toInt(),
            url: Uri.tryParse(chapter.url) ?? source.base.resolve(chapter.url),
          ),
      ],
    );
  });

  @override
  Future<String> read(Source source, RemoteChapter chapter) => _withChallenge(
    SourceOperation.read,
    source.id,
    () async => _readChapter(await _dir(), source, chapter),
  );

  Future<String> _readChapter(
    String directory,
    Source source,
    RemoteChapter chapter,
  ) async {
    final pages = await api.wasmSourceChapterContent(
      dir: directory,
      sourceId: source.id,
      chapterKey: chapter.url.toString(),
    );
    return sourcePreviewText(pages);
  }

  @override
  Future<String?> readQuietly(
    Source source,
    RemoteChapter chapter,
    Future<bool> Function() mayStart,
  ) async {
    final directory = await _dir();
    if (!await mayStart()) return null;
    try {
      return await _readChapter(directory, source, chapter);
    } catch (error, stack) {
      _fail(SourceOperation.read, error, stack);
    }
  }

  @override
  Future<Uint8List> fetchCover(Source source, Uri image) async {
    try {
      return await api.wasmSourceFetchCover(
        dir: await _dir(),
        sourceId: source.id,
        url: image.toString(),
      );
    } catch (error, stack) {
      _fail(SourceOperation.cover, error, stack);
    }
  }

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async {
    try {
      final rows = await api.wasmSourceGetSettings(
        dir: await _dir(),
        sourceId: sourceId,
      );
      return [for (final row in rows) (key: row.key, value: row.value)];
    } catch (error, stack) {
      _fail(SourceOperation.readSettings, error, stack);
    }
  }

  @override
  Future<void> setSetting(String sourceId, String key, String value) async {
    try {
      await api.wasmSourceSetSetting(
        dir: await _dir(),
        sourceId: sourceId,
        key: key,
        value: value,
      );
      onSessionChanged?.call(sourceId);
    } catch (error, stack) {
      _fail(SourceOperation.writeSettings, error, stack);
    }
  }

  @override
  Future<void> mergeCookies(
    String sourceId,
    List<HarvestedCookie> cookies,
  ) async {
    try {
      await api.wasmSourceMergeCookies(
        dir: await _dir(),
        sourceId: sourceId,
        cookies: [
          for (final c in cookies)
            wire.WasmCookie(
              name: c.name,
              value: c.value,
              domain: c.domain,
              path: c.path,
              secure: c.secure,
            ),
        ],
      );
      if (cookies.isNotEmpty) onSessionChanged?.call(sourceId);
    } catch (error, stack) {
      _fail(SourceOperation.cookies, error, stack);
    }
  }
}
