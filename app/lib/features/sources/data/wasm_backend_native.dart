import 'dart:async';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show kIsWeb, listEquals, visibleForTesting;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/app_update_cache.dart' show readAppUpdateCacheStats;
import '../../../bridge/engine.dart';
import '../../../bridge/saved_media.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/picked_file.dart' show DocumentSaver;
import '../../../bridge/wire.dart' as wire;
import '../domain/book_page_actions.dart';
import '../domain/registry.dart';
import '../domain/saved_media.dart';
import '../domain/repositories/releases.dart';
import '../domain/source.dart';
import '../domain/source_diagnostics.dart';
import '../domain/source_attachments.dart';
import '../domain/source_accounts.dart';
import '../domain/source_discovery.dart';
import '../domain/source_illustrations.dart';
import '../domain/source_preferences.dart';
import '../domain/source_video.dart';
import '../domain/wasm_backend.dart';
import '../domain/webview_handoff.dart';
import 'challenge_bridge.dart';
import 'engine_book_page.dart';
import 'chapter_preview.dart';
import 'source_selection.dart';
import 'source_errors.dart';

part 'repository_releases.dart';
part 'source_requests.dart';
part 'saved_media.dart';
part 'source_attachments.dart';
part 'source_accounts.dart';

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
/// through FFI; the web build reaches the same engine through omnira-server.
final class NativeWasmBackend
    with
        _RepositoryReleases,
        _SourceRequests,
        _AttachmentOperations,
        _DeviceAccounts,
        _SavedMedia
    implements
        WasmSourceBackend,
        LegacySourceHints,
        VariantInstaller,
        SourceRequestControls,
        SourceSiteAccess,
        SourceBookSiteAccess,
        SourcePageSiteAccess,
        SourcePreferenceStore,
        SourceUserAgentControls,
        SourceBookCacheControls,
        SourceCoverCacheControls,
        SourceUpdateCacheControls,
        CachedRepositoryReader,
        SourceRollback,
        SourceRollbackSet,
        SourceDiagnosticsReader,
        SourceHealthReader,
        SourceDiscovery,
        IllustratedLookup,
        SelectedIllustratedSource,
        IllustratedProgressStore,
        VideoSource,
        PlaybackCatalogSource,
        VideoOptionSource,
        CatalogFilterFields,
        ScopedCatalog,
        ProgressiveCatalog,
        PersistentBookCache,
        QuietChapterCatalog,
        SourceArtwork {
  NativeWasmBackend({
    this.directory,
    this.onCover,
    this.onSessionChanged,
    this.siteLabels,
    WebViewChallengeBridge? challengeBridge,
    this._prepareVerification,
  }) : challengeBridge = challengeBridge ?? createChallengeBridge();

  final String? directory;
  final void Function(Source source, Uri book, Uri image)? onCover;
  @override
  final void Function(String sourceId)? onSessionChanged;
  final SiteLabels? Function()? siteLabels;
  final WebViewChallengeBridge challengeBridge;
  final PrepareVerification? _prepareVerification;
  Future<String>? _root;
  Future<void> _sessionWrites = Future<void>.value();
  @override
  int _accessGeneration = 0;
  final _coverUrls = <(String, Uri), String>{};

  void _rememberCover(Source source, Uri bookUrl, String rawCover) {
    final image = Uri.tryParse(rawCover);
    if (image == null) return;
    final key = (source.id, bookUrl);
    _coverUrls.remove(key);
    if (_coverUrls.length >= 512) _coverUrls.remove(_coverUrls.keys.first);
    _coverUrls[key] = rawCover;
    onCover?.call(source, bookUrl, image);
  }

  Future<String> get sourceDirectory => _dir();

  @override
  Future<String> hostUserAgent() async {
    try {
      final config = await userAgentConfig();
      return config.effectiveUserAgent;
    } catch (error, stack) {
      try {
        await ensureEngine();
        return await api.wasmSourceUserAgent();
      } catch (_) {
        _fail(SourceOperation.diagnostics, error, stack);
      }
    }
  }

  UserAgentConfig _mapUserAgentConfig(wire.WasmUserAgentConfig raw) => (
    defaultUserAgent: raw.defaultUserAgent,
    globalUserAgent: raw.globalUserAgent,
    sourceUserAgent: raw.sourceUserAgent,
    effectiveUserAgent: raw.effectiveUserAgent,
  );

  @override
  Future<UserAgentConfig> userAgentConfig({String? sourceId}) async {
    try {
      final dir = await _dir();
      final raw = await api.wasmSourceUserAgentConfig(
        dir: dir,
        sourceId: sourceId,
      );
      return _mapUserAgentConfig(raw);
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<UserAgentConfig> setUserAgent({
    String? sourceId,
    String? userAgent,
  }) async {
    try {
      final dir = await _dir();
      final raw = await api.wasmSourceSetUserAgent(
        dir: dir,
        sourceId: sourceId,
        userAgent: userAgent,
      );
      return _mapUserAgentConfig(raw);
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<BookDetails?> loadCachedBook(Source source, RemoteBook book) async {
    if (source.sha256.isEmpty) return null;
    try {
      final dir = await _dir();
      final raw = await api.wasmSourceCachedBook(
        dir: dir,
        sourceId: source.id,
        expectedSha256: source.sha256,
        bookUrl: book.url.toString(),
      );
      if (raw == null) return null;
      final resolvedUrl = sourceUrl(raw.bookUrl, base: source.base);
      if (resolvedUrl != book.url) return null;
      if (raw.coverUrl case final cover?) {
        _rememberCover(source, resolvedUrl, cover);
      }
      final chapters = <RemoteChapter>[];
      for (final item in raw.chapters) {
        final url = Uri.tryParse(item.url);
        if (url == null) continue;
        chapters.add((title: item.title, url: url, uploadedAtMs: null));
      }
      return (
        book: (
          title: raw.title.isNotEmpty ? raw.title : book.title,
          author: raw.author.isNotEmpty ? raw.author : book.author,
          url: resolvedUrl,
        ),
        summary: raw.summary,
        genres: raw.genres == null
            ? null
            : List<String>.unmodifiable(raw.genres!),
        publicationStatus: raw.publicationStatus,
        chapters: List<RemoteChapter>.unmodifiable(chapters),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> storeCachedBook(Source source, BookDetails details) async {
    if (source.sha256.isEmpty) return;
    try {
      final dir = await _dir();
      await api.wasmSourceStoreCachedBook(
        dir: dir,
        sourceId: source.id,
        expectedSha256: source.sha256,
        book: wire.WasmCachedBook(
          bookUrl: details.book.url.toString(),
          title: details.book.title,
          author: details.book.author,
          summary: details.summary,
          coverUrl: _coverUrls[(source.id, details.book.url)],
          genres: details.genres,
          publicationStatus: details.publicationStatus,
          chapters: [
            for (final c in details.chapters)
              wire.WasmCachedChapter(url: c.url.toString(), title: c.title),
          ],
        ),
      );
    } catch (_) {
      // Cache persistence is strictly best-effort.
    }
  }

  @override
  Future<void> invalidateCachedBook(Source source, Uri bookUrl) async {
    try {
      final dir = await _dir();
      await api.wasmSourceInvalidateCachedBook(
        dir: dir,
        sourceId: source.id,
        bookUrl: bookUrl.toString(),
      );
    } catch (_) {
      // Cache invalidation is strictly best-effort.
    }
  }

  @override
  Future<BookCacheStats> bookCacheStats({bool clear = false}) async {
    try {
      final dir = await _dir();
      final raw = await api.wasmSourceBookCacheStats(dir: dir, clear: clear);
      if (clear) _coverUrls.clear();
      return (bookCount: raw.bookCount, totalBytes: raw.totalBytes);
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<CoverCacheStats> coverCacheStats({bool clear = false}) async {
    try {
      final dir = await _dir();
      final raw = await api.wasmSourceCoverCacheStats(dir: dir, clear: clear);
      return (fileCount: raw.fileCount, totalBytes: raw.totalBytes);
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<UpdateCacheStats> updateCacheStats({bool clear = false}) async {
    try {
      final raw = await readAppUpdateCacheStats(clear: clear);
      return (fileCount: raw.fileCount, totalBytes: raw.totalBytes);
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
    }
  }

  @override
  Future<void> clearSession(
    Source source, {
    required bool Function() approved,
  }) => _sessionWrite(() async {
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
  });

  // A clear or lock must take effect after any already submitted grant.
  Future<T> _sessionWrite<T>(Future<T> Function() write) {
    final request = _sessionWrites.then<T>((_) => write());
    _sessionWrites = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  @override
  Future<void> revokeWebsiteAccess({bool preservePrompt = false}) {
    if (!preservePrompt) _accessGeneration++;
    if (_root == null) return Future<void>.value();
    return _sessionWrite(() async {
      try {
        if (preservePrompt) {
          await api.wasmPauseAccess(dir: await _dir());
        } else {
          await api.wasmRevokeAccess(dir: await _dir());
        }
      } catch (error, stack) {
        _fail(SourceOperation.access, error, stack);
      }
    });
  }

  List<SourceRequestAccess> _requestRows(
    Source source,
    List<wire.WasmRequestAccess> rows,
  ) {
    final origins = <String>{};
    final result = <SourceRequestAccess>[];
    for (final row in rows) {
      if (!source.effectiveOrigins.contains(row.origin) ||
          !origins.add(row.origin) ||
          (row.events && !row.canReadEvents) ||
          (row.sockets && !row.canReadSockets) ||
          (row.writes && !row.canWrite) ||
          (row.cookies && !row.canUseCookies) ||
          ((row.hasToken || row.account != null) && !row.canUseToken)) {
        throw const SourceFailure(
          SourceIssue.permissionDenied,
          operation: SourceOperation.access,
        );
      }
      if (!row.canWrite &&
          !row.canUseCookies &&
          !row.canUseToken &&
          !row.canReadEvents &&
          !row.canReadSockets) {
        continue;
      }
      result.add((
        origin: row.origin,
        canWrite: row.canWrite,
        canUseCookies: row.canUseCookies,
        canUseToken: row.canUseToken,
        account: _accountInfo(row.account),
        canReadEvents: row.canReadEvents,
        canReadSockets: row.canReadSockets,
        sockets: row.sockets,
        events: row.events,
        writes: row.writes,
        cookies: row.cookies,
        hasToken: row.hasToken,
      ));
    }
    return List.unmodifiable(result);
  }

  @override
  Future<List<SourceRequestAccess>> requestAccess(Source source) async {
    await _sessionWrites;
    return _readRequestAccess(source);
  }

  Future<List<SourceRequestAccess>> _readRequestAccess(Source source) async {
    if (source.sha256.length != 64) return const [];
    try {
      final rows = await api.wasmSourceAccess(
        dir: await _dir(),
        selection: wasmSelection(source),
      );
      return _requestRows(source, rows);
    } catch (error, stack) {
      _fail(SourceOperation.access, error, stack);
    }
  }

  @override
  Future<List<SourceRequestAccess>> setRequestAccess(
    Source source, {
    required SourceRequestAccess reviewed,
    required bool events,
    required bool sockets,
    required bool writes,
    required bool cookies,
    required String bearer,
    required String refreshBearer,
    required bool removeToken,
    required bool consent,
    required bool Function() approved,
  }) async {
    final keepAccount =
        !removeToken &&
        bearer.isEmpty &&
        (reviewed.account?.connected == true ||
            reviewed.account?.canRenew == true);
    if (!consent ||
        (events && !reviewed.canReadEvents) ||
        (sockets && !reviewed.canReadSockets) ||
        (writes && !reviewed.canWrite) ||
        (cookies && !reviewed.canUseCookies) ||
        ((bearer.isNotEmpty || refreshBearer.isNotEmpty) &&
            (kIsWeb || !reviewed.canUseToken)) ||
        (bearer.isEmpty && refreshBearer.isNotEmpty) ||
        (reviewed.hasToken && bearer.isEmpty && !removeToken && !keepAccount) ||
        (removeToken && bearer.isNotEmpty)) {
      throw const SourceFailure(
        SourceIssue.permissionDenied,
        operation: SourceOperation.access,
      );
    }
    final generation = _accessGeneration;
    return _sessionWrite(() async {
      const stale = SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.access,
      );
      if (generation != _accessGeneration || !approved()) throw stale;
      final dir = await _dir();
      final current = await _readRequestAccess(source);
      if (!current.any((entry) => sameSourceRequest(entry, reviewed)) ||
          generation != _accessGeneration ||
          !approved()) {
        throw stale;
      }
      try {
        final rows = await api.wasmSourceSetAccess(
          dir: dir,
          selection: wasmSelection(source),
          approval: wire.WasmRequestApproval(
            origin: reviewed.origin,
            keepAccount: keepAccount,
            events: events,
            sockets: sockets,
            writes: writes,
            cookies: cookies,
            bearer: bearer,
            refreshBearer: refreshBearer,
            consent: consent,
          ),
        );
        if (generation != _accessGeneration) throw stale;
        onSessionChanged?.call(source.id);
        return _requestRows(source, rows);
      } catch (error, stack) {
        // A transport exception may include the request. Retain the code only.
        final failure = sourceAdapterFailure(SourceOperation.access, error);
        Error.throwWithStackTrace(
          SourceFailure(failure.issue, operation: SourceOperation.access),
          stack,
        );
      }
    });
  }

  @override
  Future<List<SourceHealth>> sourceHealth(Source source) async {
    try {
      final rows = await api.wasmSourceHealth(
        dir: await _dir(),
        selection: wasmSelection(source),
      );
      return [
        for (final row in rows)
          (
            operation: row.operation,
            state: row.state,
            attempts: row.attempts,
            failures: row.failures,
            lastMs: row.lastMs,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              row.updatedAt.toInt(),
            ),
          ),
      ];
    } catch (error, stack) {
      _fail(SourceOperation.diagnostics, error, stack);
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

  Future<void> _confirmBrowserOwner(Source source) async {
    final installed = await api.wasmListSources(dir: await _dir());
    if (!installed.any(
      (entry) =>
          entry.enabled &&
          entry.id == source.id &&
          entry.sha256 == source.sha256 &&
          listEquals(entry.approvedOrigins, source.effectiveOrigins) &&
          listEquals(entry.coverOrigins, source.coverOrigins),
    )) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.verify,
      );
    }
  }

  @override
  Future<SiteVisit> visitBookSite(
    Source source,
    BookPageTarget target, {
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) => visitPage(
    source,
    target.bookUrl,
    book: target,
    labels: labels,
    current: current,
    changes: changes,
  );

  @override
  Future<SiteVisit> visitPage(
    Source source,
    Uri url, {
    BookPageTarget? book,
    int? chapterIndex,
    BookSiteFetch? fetch,
    ChapterSiteFetch? chapterFetch,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) async {
    bool originAllowed(String candidate) {
      if (source.effectiveOrigins.contains(candidate)) return true;
      final parsed = Uri.tryParse(candidate);
      if (parsed == null) return false;
      final host = parsed.host.toLowerCase();
      final altHost = host.startsWith('www.') ? host.substring(4) : 'www.$host';
      final alt = parsed.replace(host: altHost).origin;
      return source.effectiveOrigins.contains(alt);
    }

    if ((book != null &&
            (source.id != book.sourceId ||
                chapterIndex == null && url != book.bookUrl)) ||
        (chapterIndex != null && (book == null || chapterIndex < 0)) ||
        (fetch != null && (book == null || chapterIndex != null)) ||
        (chapterFetch != null &&
            (chapterIndex == null || source.illustratedOnly || source.adult)) ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.path.isEmpty ||
        url.path == '/' ||
        !originAllowed(url.origin)) {
      throw const SourceFailure(
        SourceIssue.permissionDenied,
        operation: SourceOperation.verify,
      );
    }
    final generation = _accessGeneration;
    bool active() => current() && generation == _accessGeneration;
    if (!active()) return SiteVisit.cancelled;
    try {
      await _confirmBrowserOwner(source);
      if (!active()) return SiteVisit.cancelled;
      final reply = await visitServerSite(
        wasmSelection(source),
        url,
        recoverSession: false,
        directory: kIsWeb ? null : await _dir(),
        book: book,
        page: book == null || chapterIndex != null ? url : null,
        chapterIndex: chapterIndex,
        fetchLabel: chapterFetch?.label ?? fetch?.label,
        open: chapterFetch?.open ?? fetch?.open,
        chapterReceived: chapterFetch?.received,
        received: fetch == null
            ? null
            : (result) => fetch.received(
                EngineBookPage(plain: true),
                EngineBookPage.project(result),
              ),
        labels: labels,
        current: active,
        changes: changes,
      );
      if (!active() || reply == 'closed') return SiteVisit.cancelled;
      if (reply == 'chapterFetched' && chapterFetch != null) {
        return SiteVisit.chapterFetched;
      }
      if (!kIsWeb && reply == 'native') return SiteVisit.nativeBrowser;
      return reply == 'continued' ? SiteVisit.completed : SiteVisit.cancelled;
    } catch (error, stack) {
      _fail(SourceOperation.verify, error, stack);
    }
  }

  @override
  Future<SiteVisit> visitSite(
    Source source, {
    required bool recoverSession,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) async {
    final site = source.website;
    final generation = _accessGeneration;
    bool active() => generation == _accessGeneration && current();
    if (site == null || !active()) return SiteVisit.cancelled;
    try {
      await _confirmBrowserOwner(source);
      if (!active()) return SiteVisit.cancelled;
      final cookies =
          recoverSession &&
          (await requestAccess(source)).any(
            (row) =>
                row.origin == site.origin && row.canUseCookies && row.cookies,
          );
      if (!active()) return SiteVisit.cancelled;
      if (kIsWeb) {
        final result = await visitServerSite(
          wasmSelection(source),
          site,
          recoverSession: cookies,
          labels: labels,
          changes: changes,
          current: active,
        );
        if (result == 'closed' || !active()) return SiteVisit.cancelled;
        if (result == 'signedIn') onSessionChanged?.call(source.id);
        return SiteVisit.completed;
      }
      if (!cookies) return SiteVisit.nativeBrowser;
      // A cookie grant alone cannot turn a legacy HTML request into a login.
      final bound = await _beginVerification(
        source.id,
        WebViewChallengeRequest(url: site.toString()),
      );
      if (!active()) return SiteVisit.cancelled;
      if (!bound.$1.sessionOnly) return SiteVisit.nativeBrowser;
      final accepted = await _solveAndCache(
        source.id,
        bound.$1,
        cancelled: () => !active(),
        bound: bound,
        changes: changes,
      );
      if (!accepted || !active()) return SiteVisit.cancelled;
      await _confirmBrowserOwner(source);
      return active() ? SiteVisit.completed : SiteVisit.cancelled;
    } catch (error, stack) {
      _fail(SourceOperation.verify, error, stack);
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

  /// Only foreground reads can cross a browser handoff. The original closure
  /// retains the selected key, filters, edition and cursor. No write is retried.
  @override
  Future<T> _withChallenge<T>(
    SourceOperation operation,
    Source source,
    Future<T> Function() run, {
    bool Function()? cancelled,
    bool Function()? whilePresented,
    bool translate = true,
  }) async {
    final epoch = _accessGeneration;
    bool stale() => epoch != _accessGeneration || cancelled?.call() == true;
    void requireCurrent() {
      if (stale()) throw const SourceFailure(SourceIssue.cancelled);
    }

    Future<void> confirmSelection() async {
      requireCurrent();
      await _confirmBrowserOwner(source);
      requireCurrent();
    }

    final seen = <String>{};
    var usedSession = false;
    var resumedRead = false;
    while (true) {
      requireCurrent();
      try {
        final value = kIsWeb
            ? await serverSourceRead(
                wasmSelection(source),
                run,
                stale,
                labels: siteLabels?.call(),
              )
            : await run();
        // Cancellable lookups own their late results and disposal.
        if (translate) requireCurrent();
        return value;
      } catch (error, stack) {
        requireCurrent();
        final request = WebViewChallengeRequest.tryParse(error);
        if (request == null) {
          if (!translate) rethrow;
          _fail(operation, error, stack);
        }
        if (usedSession ||
            resumedRead ||
            seen.length >= 3 ||
            !seen.add(request.url)) {
          throw SourceFailure(
            usedSession ? SourceIssue.authentication : SourceIssue.verification,
            operation: SourceOperation.verify,
          );
        }
        try {
          if (!kIsWeb) await confirmSelection();
          usedSession = await _solveAndCache(
            source.id,
            request,
            cancelled: stale,
            whilePresented: whilePresented,
          );
          resumedRead = request.readScope != null;
          await confirmSelection();
        } catch (failure, trace) {
          requireCurrent();
          _fail(SourceOperation.verify, failure, trace);
        }
      }
    }
  }

  bool _showingBrowser = false;

  Future<bool> _solveAndCache(
    String sourceId,
    WebViewChallengeRequest request, {
    bool Function()? cancelled,
    bool Function()? whilePresented,
    (WebViewChallengeRequest, SubmitVerification)? bound,
    Stream<void>? changes,
  }) async {
    if (cancelled?.call() == true) return false;
    if (_showingBrowser) {
      throw const SourceFailure(
        SourceIssue.busy,
        operation: SourceOperation.verify,
      );
    }
    final epoch = _accessGeneration;
    bool stale() => epoch != _accessGeneration || cancelled?.call() == true;
    _showingBrowser = true;
    try {
      // A server without a solver cannot delegate to a browser-only client.
      // Let the unsupported bridge report its localized failure immediately.
      if (challengeBridge is UnsupportedWebViewChallengeBridge) {
        await challengeBridge.solveChallenge(request);
        return false;
      }
      final prepare = _prepareVerification;
      final (prompt, submit) =
          bound ??
          (prepare == null
              ? await _beginVerification(sourceId, request, interrupted: true)
              : (request, await prepare(sourceId, request.url)));
      if (stale()) return false;
      String? effectiveUa;
      if (!prompt.sessionOnly && !prompt.renderedRead) {
        try {
          effectiveUa = (await userAgentConfig(sourceId: sourceId))
              .effectiveUserAgent;
        } catch (_) {
          effectiveUa = null;
        }
      }
      final effectivePrompt = effectiveUa == null
          ? prompt
          : prompt.withUserAgent(effectiveUa);
      final bridge = challengeBridge;
      final solution = bridge is ScopedWebViewChallengeBridge
          ? await bridge.solveWhileCurrent(
              effectivePrompt,
              changes: changes ?? const Stream<void>.empty(),
              current: () => !stale(),
              whilePresented: whilePresented == null
                  ? null
                  : () => epoch == _accessGeneration && whilePresented(),
            )
          : await bridge.solveChallenge(effectivePrompt);
      // A replacement search or installation can make this handoff obsolete
      // while the native verification screen is open.
      if (stale()) return false;
      if (solution == null) {
        throw const SourceFailure(
          SourceIssue.cancelled,
          operation: SourceOperation.verify,
        );
      }
      // Mobile and Rust both check the complete normalized URL before
      // accepting a document. Never turn an isolated fetch into a sign-in.
      if (prompt.renderedRead &&
              (solution.cookies.isNotEmpty ||
                  solution.html.trim().isEmpty ||
                  solution.html.length > 2 * 1024 * 1024) ||
          prompt.sessionOnly &&
              (solution.html.isNotEmpty || solution.cookies.isEmpty)) {
        throw const SourceFailure(
          SourceIssue.verification,
          operation: SourceOperation.verify,
        );
      }
      await submit(solution);
      if (stale()) return false;
      if (solution.cookies.isNotEmpty) onSessionChanged?.call(sourceId);
      return prompt.sessionOnly;
    } catch (error, stack) {
      _fail(SourceOperation.verify, error, stack);
    } finally {
      _showingBrowser = false;
    }
  }

  Future<(WebViewChallengeRequest, SubmitVerification)> _beginVerification(
    String sourceId,
    WebViewChallengeRequest request, {
    bool interrupted = false,
  }) async {
    final url = request.url;
    final dir = await _dir();
    final receipt = await api.wasmSourceBeginWebview(
      dir: dir,
      sourceId: sourceId,
      url: url,
    );
    final prompt = request.forReceipt(receipt);
    if (interrupted &&
        (!prompt.sessionOnly || prompt.apiOrigin != null) &&
        !request.matchesRead(receipt)) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.verify,
      );
    }
    Future<void> submit(WebViewChallengeSolution solution) =>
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
                expiresAtUnix: c.expiresAtUnix,
              ),
          ],
          receipt: receipt,
        );
    return (prompt, submit);
  }

  @override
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

  @override
  Future<({Source source, Uri url})?> legacyMatch(
    int bookId,
    List<Source> sources,
  ) async {
    final session = _accessGeneration;
    try {
      final match = await api.wasmLegacyMatch(
        dir: await _dir(),
        db: await EngineDatabase().path,
        bookId: bookId,
      );
      if (match == null || session != _accessGeneration) return null;
      final selected = match.selection;
      for (final source in sources) {
        if (source.id == selected.sourceId &&
            !source.adult &&
            source.sha256 == selected.expectedSha256 &&
            listEquals(source.effectiveOrigins, selected.expectedOrigins) &&
            listEquals(source.coverOrigins, selected.expectedCoverOrigins)) {
          final url = Uri.parse(match.bookUrl);
          if (url.origin == source.base.origin) {
            return (source: source, url: url);
          }
        }
      }
      return null;
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  Source _mapSource(
    wire.WasmInstalledSource row, [
    wire.WasmSourceProfile? profile,
  ]) {
    final origins = List<String>.unmodifiable(row.approvedOrigins);
    final base = Uri.parse(origins.first);
    final feeds = profile?.listings;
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
      orders: feeds == null
          ? SourceOrder.values
          : List<SourceOrder>.unmodifiable(
              feeds.map((row) => SourceOrder.listing(row.id, row.label)),
            ),
      canBrowse: feeds == null || feeds.isNotEmpty,
      extractor: profile?.extractor ?? false,
      extractorOnly: profile?.extractorOnly ?? false,
      metadataOnly: profile?.metadataOnly ?? false,
      supportedTypes: List.unmodifiable(profile?.supportedTypes ?? const []),
      healthState: profile?.healthState,
      supportsContent: profile?.content,
      supportsPlayback: profile?.playback,
      supportsDiscovery: profile?.discovery,
    );
  }

  InstalledSource _mapInstalled(
    wire.WasmInstalledSource row, [
    wire.WasmSourceProfile? profile,
  ]) => InstalledSource(
    _mapSource(row, profile),
    row.repositoryUrl == null ? null : Uri.tryParse(row.repositoryUrl!),
    row.enabled,
  );

  @override
  Never _fail(SourceOperation operation, Object error, StackTrace stack) =>
      Error.throwWithStackTrace(sourceAdapterFailure(operation, error), stack);

  @override
  Future<List<InstalledSource>> load() async {
    try {
      final rows = await api.wasmListSourceProfiles(dir: await _dir());
      return [for (final row in rows) _mapInstalled(row.source, row)];
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
    }
  }

  @override
  Future<SourceRecoverySet?> recoverySet(Source current) async {
    try {
      final dir = await _dir();
      final selection = wasmSelection(current);
      final reviewed = await api.wasmSourceRecoverySet(
        dir: dir,
        selection: selection,
      );
      if (reviewed.isEmpty) return null;
      if (reviewed.length < 2 || reviewed.length > 32) {
        throw const SourceFailure(
          SourceIssue.rollbackInvalid,
          operation: SourceOperation.rollback,
        );
      }
      return (
        members: List<SourceRecoveryMember>.unmodifiable([
          for (final row in reviewed)
            (
              current: _mapInstalled(row.current),
              previous: row.previous == null
                  ? null
                  : _mapInstalled(row.previous!),
            ),
        ]),
        restore: ({required bool consent}) async {
          if (!consent) {
            throw const SourceFailure(
              SourceIssue.cancelled,
              operation: SourceOperation.rollback,
            );
          }
          try {
            // Return the unchanged host receipt, including detached members.
            await api.wasmSourceRollbackSet(
              dir: dir,
              selection: selection,
              reviewed: reviewed,
              consent: consent,
            );
            for (final row in reviewed) {
              onSessionChanged?.call(row.current.id);
            }
          } catch (error, stack) {
            _fail(SourceOperation.rollback, error, stack);
          }
        },
      );
    } catch (error, stack) {
      _fail(SourceOperation.rollback, error, stack);
    }
  }

  @override
  Future<SourceRollbackCandidate?> rollbackCandidate(Source current) async {
    try {
      final dir = await _dir();
      final selection = wasmSelection(current);
      final reviewed = await api.wasmSourceRollbackCandidate(
        dir: dir,
        selection: selection,
      );
      if (reviewed == null) return null;
      return (
        previous: _mapInstalled(reviewed),
        restore: ({required bool consent}) async {
          if (!consent) {
            throw const SourceFailure(
              SourceIssue.cancelled,
              operation: SourceOperation.rollback,
            );
          }
          try {
            final row = await api.wasmSourceRollback(
              dir: dir,
              selection: selection,
              reviewed: reviewed,
              consent: consent,
            );
            onSessionChanged?.call(current.id);
            return _mapInstalled(row);
          } catch (error, stack) {
            _fail(SourceOperation.rollback, error, stack);
          }
        },
      );
    } catch (error, stack) {
      _fail(SourceOperation.rollback, error, stack);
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
    if (entry.cachedOnly || iconUrl == null || iconUrl.isEmpty) return null;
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
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) =>
      _fetchRepositoryIndex(url, cached: false);

  @override
  Future<WasmRepoIndex> fetchRepositoryIndexCached(Uri url) =>
      _fetchRepositoryIndex(url, cached: true);

  Future<WasmRepoIndex> _fetchRepositoryIndex(
    Uri url, {
    required bool cached,
  }) async {
    try {
      final session = _accessGeneration;
      final dir = await _dir();
      if (session != _accessGeneration) {
        throw const SourceFailure(SourceIssue.locked);
      }
      if (!url.hasQuery) {
        try {
          final review = cached
              ? await api.wasmRepositoryReviewCached(
                  dir: dir,
                  url: url.toString(),
                  consent: true,
                )
              : await api.wasmRepositoryReview(
                  dir: dir,
                  url: url.toString(),
                  consent: true,
                );
          return _reviewedIndex(url, review);
        } catch (error) {
          // Only the engine can classify a canonical URL as legacy.
          if (error.toString() != 'repository.legacy') rethrow;
        }
      }
      if (session != _accessGeneration) {
        throw const SourceFailure(SourceIssue.locked);
      }
      final idx = cached
          ? await api.wasmFetchRepositoryIndexCached(
              dir: dir,
              url: url.toString(),
            )
          : await api.wasmFetchRepositoryIndexForPreview(
              dir: dir,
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
              supportedTypes: List.unmodifiable(s.supportedTypes ?? const []),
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
  Future<List<LocalWasmPreview>> inspectVariants(Uint8List bytes) async {
    try {
      await ensureEngine();
      return [
        for (final info in await api.wasmInspectVariants(wasmBytes: bytes))
          _localPreview(info, bytes),
      ];
    } catch (error, stack) {
      _fail(SourceOperation.inspect, error, stack);
    }
  }

  @override
  Future<Source> installVariant(
    LocalWasmPreview preview, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  }) async {
    try {
      return _mapSource(
        await api.wasmInstallVariant(
          dir: await _dir(),
          wasmBytes: Uint8List.fromList(preview.bytes),
          sourceId: preview.id,
          sha256: preview.sha256,
          approvedOrigins: approvedOrigins,
          coverOrigins: coverOrigins,
          consent: true,
        ),
      );
    } catch (error, stack) {
      _fail(SourceOperation.installLocal, error, stack);
    }
  }

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) async {
    try {
      await ensureEngine();
      final info = await api.wasmInspectBytes(wasmBytes: bytes);
      return _localPreview(info, bytes);
    } catch (error, stack) {
      _fail(SourceOperation.inspect, error, stack);
    }
  }

  LocalWasmPreview _localPreview(
    wire.WasmSourceInspect info,
    Uint8List bytes,
  ) => LocalWasmPreview(
    id: info.id,
    name: info.name,
    language: info.lang,
    supportedTypes: List.unmodifiable(info.supportedTypes ?? const []),
    version: info.version,
    adult: info.nsfw,
    baseUrls: List.unmodifiable(info.baseUrls),
    description: info.description,
    sha256: info.sha256,
    bytes: bytes,
  );

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    if (entry.cachedOnly) {
      throw const SourceFailure(SourceIssue.releaseExpired);
    }
    try {
      if (entry.release case final release?) {
        if (release.repository != repository ||
            !entry.installable ||
            !listEquals(approvedOrigins, entry.origins) ||
            !listEquals(coverOrigins, entry.coverOrigins)) {
          throw const SourceFailure(SourceIssue.releaseExpired);
        }
        final session = _accessGeneration;
        final dir = await _dir();
        if (session != _accessGeneration) {
          throw const SourceFailure(SourceIssue.locked);
        }
        if (entry.dependencyPlan.isNotEmpty) {
          final root = await api.wasmRepositoryInstallSet(
            dir: dir,
            url: release.repository.toString(),
            release: release.receipt,
            members: [for (final item in entry.dependencyPlan) item.token],
            approved: true,
          );
          for (final item in entry.dependencyPlan) {
            if (item.action != 'reuse') onSessionChanged?.call(item.id);
          }
          onSessionChanged?.call(root.id);
          return _mapSource(root);
        }
        return _mapSource(
          await api.wasmRepositoryInstall(
            dir: dir,
            url: release.repository.toString(),
            release: release.receipt,
            approved: true,
          ),
        );
      }
      final installed = await api.wasmInstallFromUrlForSource(
        dir: await _dir(),
        entry: wire.WasmRepoEntry(
          id: entry.id,
          name: entry.name,
          lang: entry.language,
          supportedTypes: entry.supportedTypes,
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
      _rememberCover(source, bookUri, coverUrl);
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

  List<DiscoveryOption> _discoveryOptions(List<wire.DiscoveryOption> values) =>
      List<DiscoveryOption>.unmodifiable(
        values.map(
          (value) => (key: value.key, label: value.label, kind: value.kind),
        ),
      );

  @override
  Future<DiscoverySchema> discoverySchema(Source source) async {
    if (!source.mayHaveDiscovery) {
      const empty = <DiscoveryOption>[];
      return (
        sections: empty,
        facets: empty,
        sorts: empty,
        variants: empty,
        editions: empty,
      );
    }
    try {
      final schema = await api.wasmDiscoverySchema(
        dir: await _dir(),
        selection: wasmSelection(source),
      );
      return (
        sections: _discoveryOptions(schema.sections),
        facets: _discoveryOptions(schema.facets),
        sorts: _discoveryOptions(schema.sorts),
        variants: _discoveryOptions(schema.variants),
        editions: _discoveryOptions(schema.editions),
      );
    } catch (error, stack) {
      _fail(SourceOperation.browse, error, stack);
    }
  }

  DiscoveryItem _discoveryItem(Source source, wire.DiscoveryItem item) => (
    key: item.key,
    kind: item.kind,
    book: mapBook(
      source,
      key: item.bookUrl,
      title: item.title,
      author: item.author,
      coverUrl: item.coverUrl,
    ),
    chapterUrl: item.chapterUrl == null ? null : Uri.parse(item.chapterUrl!),
    episodeKey: item.episodeKey,
    relation: item.relation,
    edition: item.edition,
    summary: item.summary,
    releaseAt: item.releaseAtMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(item.releaseAtMs!.toInt()),
    position: item.position,
  );

  static final _discoverySession = Random.secure().nextInt(0x7fffffff);
  static int _discoverySequence = 0;

  @override
  DiscoveryQuery discover(
    Source source,
    DiscoveryRequest request, {
    required bool Function() approved,
  }) {
    final id = 'discovery.$_discoverySession.${++_discoverySequence}';
    final selected = wasmSelection(source);
    final filters = request.selection;
    var stopped = false;
    String? started;
    bool cancelled() => stopped || !approved();
    Future<DiscoveryPage> run() =>
        _withChallenge(SourceOperation.discovery, source, () async {
          final directory = await _dir();
          if (cancelled()) throw const SourceFailure(SourceIssue.cancelled);
          started = directory;
          final page = await api.wasmDiscoveryQuery(
            dir: directory,
            selection: selected,
            operationId: id,
            consent: true,
            request: wire.DiscoveryRequest(
              section: request.section,
              query: request.query,
              bookUrl: request.bookUrl?.toString(),
              target: request.target,
              include: filters.include,
              exclude: filters.exclude,
              sort: filters.sort,
              variant: filters.variant,
              preferredEdition: filters.preferredEdition,
              cursor: request.cursor,
            ),
          );
          if (cancelled()) throw const SourceFailure(SourceIssue.cancelled);
          return (
            items: List<DiscoveryItem>.unmodifiable(
              page.items.map((row) => _discoveryItem(source, row)),
            ),
            suggestions: List<String>.unmodifiable(page.suggestions),
            actions: List<DiscoveryAction>.unmodifiable([
              for (final action in page.actions)
                (
                  section: action.section,
                  label: action.label,
                  target: action.target,
                  bookUrl: action.bookUrl == null
                      ? null
                      : Uri.parse(action.bookUrl!),
                ),
            ]),
            nextCursor: page.nextCursor,
          );
        }, cancelled: cancelled);

    Future<void> cancel() async {
      if (stopped) return;
      stopped = true;
      final directory = started;
      if (directory == null) return;
      try {
        await api.wasmDiscoveryCancel(
          dir: directory,
          selection: selected,
          operationId: id,
        );
      } catch (error, stack) {
        _fail(SourceOperation.discovery, error, stack);
      }
    }

    return (result: run(), cancel: cancel);
  }

  IllustratedChapter _illustratedChapter(wire.IllustratedChapter item) =>
      (key: item.key, title: item.title, direction: item.direction);

  @override
  Future<IllustratedProgress?> illustratedProgress(
    Source source,
    Uri book, {
    int? bookId,
    String? bookTitle,
  }) async {
    try {
      final dir = await _dir();
      final db = await EngineDatabase().path;
      final selection = wasmSelection(source);
      final url = book.toString();
      final owner = await api.wasmIllustratedOwner(
        db: db,
        dir: dir,
        selection: selection,
        bookUrl: url,
        bookId: bookId,
      );
      if (owner == null) {
        if (bookId != null || bookTitle == null || source.adult) return null;
        return await _illustratedVisit(
          db,
          dir,
          selection,
          url,
          bookTitle,
          null,
        );
      }
      final state = owner.progress;
      if (bookId != null && (owner.media || bookId != state.bookId)) {
        throw const SourceFailure(SourceIssue.staleModule);
      }
      return _illustratedPositions(
        state,
        db,
        dir,
        selection,
        url,
        media: owner.media,
      );
    } catch (error, stack) {
      _fail(SourceOperation.read, error, stack);
    }
  }

  /// Read without creating an owner. The first rendered page obtains its
  /// own visit ID, distinct from both saved media and ordinary book IDs.
  Future<IllustratedProgress?> _illustratedVisit(
    String db,
    String dir,
    wire.WasmSourceSelection selection,
    String url,
    String title,
    String? chapterUrl,
  ) async {
    final session = _accessGeneration;
    Future<wire.IllustratedProgress?> visit(wire.IllustratedEdit? edit) async {
      _savedSession(session);
      final result = await api.wasmIllustratedVisit(
        db: db,
        dir: dir,
        selection: selection,
        request: wire.WasmIllustratedVisit(
          bookUrl: url,
          bookTitle: title,
          chapterUrl: chapterUrl,
          recording: true,
          edit: edit,
        ),
      );
      _savedSession(session);
      return result;
    }

    final state = await visit(null);
    if (state == null) return null;
    var id = state.bookId;
    final resume = state.resume;
    return IllustratedProgress(
      visitOnly: true,
      revision: state.revision,
      resume: resume == null ? null : _position(resume),
      bookmarks: const [],
      save: (revision, change, chapter, pageId, offset) async {
        try {
          final next = await visit(
            wire.IllustratedEdit(
              bookId: id,
              revision: revision,
              chapterKey: chapter,
              pageId: pageId,
              offset: offset,
              action: change.name,
            ),
          );
          if (next == null ||
              next.bookId == 0 ||
              (id != 0 && id != next.bookId)) {
            throw const SourceFailure(SourceIssue.staleModule);
          }
          id = next.bookId;
          return next.revision;
        } catch (error, stack) {
          _fail(SourceOperation.read, error, stack);
        }
      },
    );
  }

  IllustratedPosition _position(wire.IllustratedPosition row) => (
    chapterKey: row.chapterKey,
    pageKey: row.pageKey,
    page: row.page,
    offset: row.offset,
  );

  IllustratedProgress _illustratedPositions(
    wire.IllustratedProgress state,
    String db,
    String dir,
    wire.WasmSourceSelection selection,
    String url, {
    required bool media,
    bool linked = false,
  }) {
    return IllustratedProgress(
      revision: state.revision,
      resume: state.resume == null ? null : _position(state.resume!),
      bookmarks: state.bookmarks.map(_position).toList(growable: false),
      confirm: !linked
          ? null
          : (revision, chapter, pageId) async {
              final stamp = await api.readerPosition(db: db, id: state.bookId);
              final confirmed = await api.wasmIllustratedSave(
                db: db,
                dir: dir,
                selection: selection,
                bookUrl: url,
                edit: wire.IllustratedEdit(
                  bookId: state.bookId,
                  revision: revision,
                  chapterKey: chapter,
                  pageId: pageId,
                  offset: 0,
                  action: 'confirm',
                ),
              );
              return confirmed == revision ? stamp.revision : null;
            },
      save: (revision, change, chapter, pageId, offset) async {
        try {
          final persist = media
              ? api.wasmSavedMediaPosition
              : api.wasmIllustratedSave;
          return await persist(
            db: db,
            dir: dir,
            selection: selection,
            bookUrl: url,
            edit: wire.IllustratedEdit(
              bookId: state.bookId,
              revision: revision,
              chapterKey: chapter,
              pageId: pageId,
              offset: offset,
              action: change.name,
            ),
          );
        } catch (error, stack) {
          _fail(SourceOperation.read, error, stack);
        }
      },
    );
  }

  @override
  IllustratedRequest<OpenIllustrations> openIllustratedChapter(
    Source source,
    Uri book,
    RemoteChapter chapter, {
    String? bookTitle,
    required IllustratedLink? link,
    required List<String> approvedOrigins,
    required bool adultConsent,
    required bool privateReading,
    required bool Function() current,
  }) => _request<OpenIllustrations>(
    source,
    SourceOperation.read,
    (dir, selection, operationId, active) async {
      final db = await EngineDatabase().path;
      active();
      final url = book.toString();
      final result = await api.wasmIllustratedOpenChapter(
        db: db,
        dir: dir,
        selection: selection,
        request: wire.IllustratedChapterRequest(
          bookUrl: url,
          chapterUrl: chapter.url.toString(),
          chapterTitle: chapter.title,
          bookId: link?.bookId,
          linkRevision: link?.revision,
          ordinal: link?.ordinal,
          operationId: operationId,
          approvedOrigins: approvedOrigins,
          consent: approvedOrigins.isNotEmpty,
          adultConsent: adultConsent,
          privateReading: privateReading,
        ),
      );
      final raw = result.plan;
      final plan = raw == null ? null : _plan(raw, raw.chapter.key);
      final progress = result.progress;
      if ((result.cached && (privateReading || approvedOrigins.isNotEmpty)) ||
          (plan != null && result.cached != approvedOrigins.isEmpty) ||
          (progress != null &&
              (privateReading ||
                  progress.bookId <= 0 ||
                  (link == null
                      ? adultConsent
                      : progress.bookId != link.bookId)))) {
        if (plan != null) await closeIllustratedPlan(source, book, plan);
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      IllustratedProgress? visit;
      if (plan != null &&
          progress == null &&
          link == null &&
          !privateReading &&
          !adultConsent &&
          !source.adult &&
          bookTitle != null) {
        try {
          active();
          visit = await _illustratedVisit(
            db,
            dir,
            selection,
            url,
            bookTitle,
            chapter.url.toString(),
          );
        } catch (_) {
          // A history lookup must never strand a valid reading plan. The
          // request owner still discards it if the selection was cancelled.
        }
      }
      return (
        plan: plan,
        cached: result.cached,
        progress: progress == null
            ? visit
            : _illustratedPositions(
                progress,
                db,
                dir,
                selection,
                url,
                media: link == null,
                linked: link != null,
              ),
      );
    },
    stop: api.wasmIllustratedCancelLookup,
    approved: current,
    interactive: !privateReading && approvedOrigins.isNotEmpty,
    discard: (opened) async {
      if (opened.plan case final plan?) {
        await closeIllustratedPlan(source, book, plan);
      }
    },
  );

  IllustratedIndex _index(wire.IllustratedIndex value) => (
    chapters: List<IllustratedChapter>.unmodifiable(
      value.chapters.map(_illustratedChapter),
    ),
    origins: List<String>.unmodifiable(value.origins),
    token: value.token,
  );

  @override
  Future<IllustratedIndex> illustratedIndex(Source source, Uri book) async {
    if (!source.mayHaveContent) {
      return (
        chapters: const <IllustratedChapter>[],
        origins: const <String>[],
        token: null,
      );
    }
    try {
      return _index(
        await api.wasmIllustratedIndex(
          dir: await _dir(),
          selection: wasmSelection(source),
          bookUrl: book.toString(),
        ),
      );
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  IllustratedRequest<IllustratedIndex> resolveIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex review, {
    required bool Function() approved,
  }) => _request(
    source,
    SourceOperation.catalog,
    (dir, selection, operationId, current) async {
      final token = review.token;
      if (token == null ||
          review.origins.isEmpty ||
          review.chapters.isNotEmpty) {
        throw const SourceFailure(SourceIssue.changed);
      }
      final session = _index(
        await api.wasmIllustratedResolveIndex(
          dir: dir,
          selection: selection,
          bookUrl: book.toString(),
          token: token,
          approvedOrigins: review.origins,
          operationId: operationId,
          consent: true,
        ),
      );
      if (session.token == null ||
          session.token == token ||
          session.chapters.isEmpty ||
          !listEquals(session.origins, review.origins)) {
        await closeIllustratedIndex(source, book, session);
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      return session;
    },
    stop: api.wasmIllustratedCancelLookup,
    approved: approved,
    interactive: true,
    discard: (index) => closeIllustratedIndex(source, book, index),
  );

  @override
  IllustratedRequest<IllustratedPlan> resolveIllustratedPlan(
    Source source,
    Uri book,
    IllustratedIndex index,
    String chapter, {
    required bool Function() approved,
  }) => _request(
    source,
    SourceOperation.read,
    (dir, selection, operationId, current) async {
      final token = index.token;
      if (token == null ||
          index.origins.isEmpty ||
          !index.chapters.any((row) => row.key == chapter)) {
        throw const SourceFailure(SourceIssue.changed);
      }
      final plan = await api.wasmIllustratedResolvePlan(
        dir: dir,
        selection: selection,
        bookUrl: book.toString(),
        token: token,
        chapterKey: chapter,
        approvedOrigins: index.origins,
        operationId: operationId,
        consent: true,
      );
      return _plan(plan, chapter);
    },
    stop: api.wasmIllustratedCancelLookup,
    approved: approved,
    interactive: true,
    discard: (plan) => closeIllustratedPlan(source, book, plan),
  );

  @override
  Future<void> closeIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex index,
  ) async {
    final token = index.token;
    if (token == null || index.chapters.isEmpty) return;
    try {
      await api.wasmIllustratedCloseIndex(
        dir: await _dir(),
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        token: token,
      );
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  IllustratedPlan _plan(wire.IllustratedPlan plan, String chapter) {
    if (plan.chapter.key != chapter ||
        plan.pages.isEmpty ||
        plan.origins.isEmpty) {
      throw const SourceFailure(
        SourceIssue.invalidResponse,
        operation: SourceOperation.read,
      );
    }
    return (
      chapter: _illustratedChapter(plan.chapter),
      textOmitted: plan.textOmitted == true,
      download: plan.download == null ? null : _attachmentItem(plan.download!),
      origins: List<String>.unmodifiable(plan.origins),
      pages: List<IllustratedPage>.unmodifiable([
        for (final page in plan.pages)
          (
            id: page.id,
            key: page.key,
            width: page.width,
            height: page.height,
            alt: page.alt,
            beforeText: List<String>.unmodifiable(
              page.beforeText ?? const <String>[],
            ),
            afterText: List<String>.unmodifiable(
              page.afterText ?? const <String>[],
            ),
          ),
      ]),
    );
  }

  @override
  Future<List<IllustratedChapter>> illustratedChapters(
    Source source,
    Uri book,
  ) async {
    if (!source.mayHaveContent) return const [];
    try {
      final rows = await api.wasmIllustratedCatalog(
        dir: await _dir(),
        selection: wasmSelection(source),
        bookUrl: book.toString(),
      );
      return List<IllustratedChapter>.unmodifiable(
        rows.map(_illustratedChapter),
      );
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  Future<IllustratedPlan> illustratedPlan(
    Source source,
    Uri book,
    String chapter,
  ) async {
    try {
      final plan = await api.wasmIllustratedPlan(
        dir: await _dir(),
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        chapterKey: chapter,
      );
      return _plan(plan, chapter);
    } catch (error, stack) {
      _fail(SourceOperation.read, error, stack);
    }
  }

  @override
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  }) => requestIllustratedImage(
    source,
    book,
    chapter,
    page,
    approvedOrigins: approvedOrigins,
    approved: approved,
  ).result;

  @override
  IllustratedRequest<Uint8List> requestIllustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
    bool trim = false,
  }) => _request(
    source,
    SourceOperation.read,
    (directory, selection, operationId, _) =>
        (trim
        ? api.wasmIllustratedReadTrimmedPage
        : api.wasmIllustratedReadPage)(
          dir: directory,
          selection: selection,
          request: wire.IllustratedRead(
            bookUrl: book.toString(),
            chapterKey: chapter,
            pageId: page,
            approvedOrigins: approvedOrigins,
            operationId: operationId,
            consent: true,
          ),
        ),
    approved: () => approvedOrigins.isNotEmpty && approved(),
    stop: api.wasmIllustratedCancelLookup,
  );

  @override
  Future<void> closeIllustratedPlan(
    Source source,
    Uri book,
    IllustratedPlan plan,
  ) async {
    if (plan.pages.isEmpty) return;
    try {
      await api.wasmIllustratedClose(
        dir: await _dir(),
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        chapterKey: plan.chapter.key,
        pageId: plan.pages.first.id,
      );
    } catch (error, stack) {
      _fail(SourceOperation.read, error, stack);
    }
  }

  Never _videoFailure(Object error, StackTrace stack) {
    Error.throwWithStackTrace(playbackAdapterFailure(error), stack);
  }

  Object _catalogError(Object error) {
    if (error is SourceFailure || error is PlaybackFailure) return error;
    // A malformed catalog needs recovery. A provider with no media
    // capability should simply omit the optional action.
    final code = error.toString();
    if (code == 'video.invalid' ||
        code.startsWith('source.') ||
        code.startsWith('media.')) {
      return sourceAdapterFailure(SourceOperation.catalog, error);
    }
    return playbackAdapterFailure(error);
  }

  List<PlaybackEpisode> _episodes(List<wire.VideoEpisode> rows) => [
    for (final row in rows)
      (
        key: row.key,
        title: row.title,
        season: row.season,
        broadcast: _programme(row.broadcast),
        episode: row.episode,
        choices: [for (final choice in row.choices) _edition(choice)],
      ),
  ];

  @override
  Future<List<PlaybackEpisode>> videos(Source source, Uri book) async {
    if (!source.mayHavePlayback) return const [];
    try {
      return _episodes(
        await api.wasmSourceVideos(
          dir: await _dir(),
          selection: wasmSelection(source),
          bookUrl: book.toString(),
        ),
      );
    } catch (error, stack) {
      Error.throwWithStackTrace(_catalogError(error), stack);
    }
  }

  static final _catalogToken = RegExp(r'^[0-9a-f]{64}$');
  static const _invalidCatalog = SourceFailure(
    SourceIssue.invalidResponse,
    operation: SourceOperation.catalog,
  );

  void _requireCatalogReview(Source source, PlaybackCatalogReview review) {
    final origins = review.origins;
    if (!source.mayHavePlayback ||
        review.sourceId.isEmpty ||
        review.sourceId != source.id ||
        !_catalogToken.hasMatch(review.token) ||
        origins.isEmpty ||
        !listEquals(origins, source.effectiveOrigins) ||
        origins.any((origin) => origin.trim().isEmpty) ||
        origins.toSet().length != origins.length) {
      throw _invalidCatalog;
    }
  }

  @override
  Future<PlaybackCatalog> videoCatalog(Source source, Uri book) async {
    if (!source.mayHavePlayback) {
      return (episodes: const <PlaybackEpisode>[], review: null);
    }
    final generation = _accessGeneration;
    void current() {
      if (generation != _accessGeneration) {
        throw const SourceFailure(
          SourceIssue.changed,
          operation: SourceOperation.catalog,
        );
      }
    }

    try {
      final dir = await _dir();
      current();
      final catalog = await api.wasmVideoCatalog(
        dir: dir,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
      );
      current();
      if (catalog == null) {
        final episodes = await videos(source, book);
        current();
        return (episodes: episodes, review: null);
      }
      final offer = catalog.review;
      if (offer == null) {
        return (episodes: _episodes(catalog.episodes), review: null);
      }
      if (catalog.episodes.isNotEmpty) throw _invalidCatalog;
      final review = (
        token: offer.token,
        sourceId: offer.sourceId,
        origins: List<String>.unmodifiable(offer.origins),
        audioOnly: catalog.audioOnly,
      );
      _requireCatalogReview(source, review);
      return (episodes: const <PlaybackEpisode>[], review: review);
    } catch (error, stack) {
      Error.throwWithStackTrace(_catalogError(error), stack);
    }
  }

  @override
  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String sourceId, List<String> origins)
    approve,
  }) {
    late final StreamController<List<PlaybackEpisode>> batches;
    final generation = _accessGeneration;
    final selected = wasmSelection(source);
    final id = 'video.$_discoverySession.${++_discoverySequence}';
    var stopped = false;
    String? pending;
    bool current() => !stopped && generation == _accessGeneration;

    Future<void> read() async {
      try {
        if (!current()) return;
        _requireCatalogReview(source, review);
        final origins = List<String>.unmodifiable(review.origins);
        if (!await approve(review.sourceId, origins) || !current()) return;
        final dir = await _dir();
        if (!current()) return;
        if (!listEquals(origins, source.effectiveOrigins)) {
          throw _invalidCatalog;
        }
        pending = dir;
        final rows = await api.wasmVideoResolveCatalog(
          dir: dir,
          selection: selected,
          bookUrl: book.toString(),
          token: review.token,
          operationId: id,
          consent: true,
        );
        if (!current()) return;
        if (review.audioOnly &&
            rows.any((row) => row.choices.any((choice) => !choice.audioOnly))) {
          throw _invalidCatalog;
        }
        batches.add(_episodes(rows));
      } catch (error, stack) {
        if (current()) batches.addError(_catalogError(error), stack);
      } finally {
        pending = null;
        unawaited(batches.close());
      }
    }

    batches = StreamController(
      onListen: () => unawaited(read()),
      onCancel: () async {
        stopped = true;
        final dir = pending;
        if (dir != null) await _cancelVideoResolution(dir, selected, id);
      },
    );
    return batches.stream;
  }

  Future<void> _cancelVideoResolution(
    String dir,
    wire.WasmSourceSelection selected,
    String id,
  ) async {
    try {
      await api.wasmVideoResolveCancel(
        dir: dir,
        selection: selected,
        operationId: id,
      );
    } catch (_) {
      // Local delivery is already stopped. The host enforces its own deadline.
    }
  }

  DateTime? _unixSecond(int? value) =>
      value == null || value < 0 || value > 253402300799
      ? null
      : DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);

  BroadcastProgramme? _programme(wire.VideoBroadcast? item) => item == null
      ? null
      : (
          kind: item.kind,
          channel: item.channel,
          startsAt: _unixSecond(item.startsAt?.toInt()),
          endsAt: _unixSecond(item.endsAt?.toInt()),
          replayUntil: _unixSecond(item.replayUntil?.toInt()),
          state: item.state,
          liveAllowed: item.liveAllowed,
          seekAllowed: item.seekAllowed,
        );

  PlaybackEdition _edition(
    wire.VideoQuality choice, {
    ({String token, int page})? lookup,
  }) => (
    id: choice.id,
    lookup: lookup,
    label: choice.label,
    host: choice.host,
    server: choice.server,
    language: choice.language,
    edition: choice.edition,
    codec: choice.codec,
    format: choice.format,
    resolution: choice.resolution,
    audioOnly: choice.audioOnly,
    deferred: choice.deferred_,
    adaptive: choice.adaptive,
    seekable: choice.seekable,
    live: choice.live,
    replay: choice.replay,
    expiresAt: _unixSecond(choice.expiresAt?.toInt()),
    castAllowed: choice.castAllowed,
    downloadAllowed: choice.downloadAllowed,
    subtitles: List<String>.unmodifiable(choice.subtitles),
    subtitleDownloads: Map<int, String>.unmodifiable({
      for (final index in choice.subtitleDownloads)
        if (index >= 0 && index < choice.subtitles.length)
          index: choice.subtitles[index],
    }),
  );

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String sourceId, List<String> origins)
    approve,
  }) {
    if (!server.deferred) return Stream.value([server]);
    final selected = wasmSelection(source);
    final work = book.toString();
    return videoOptionPages(
      source.id,
      approve: approve,
      directory: _dir,
      plan: (dir) => api.wasmVideoResolutionPlan(
        dir: dir,
        selection: selected,
        bookUrl: work,
        choiceId: server.id,
      ),
      load: (dir, page, token, id) => token == null
          ? api.wasmSourceVideoOptions(
              dir: dir,
              selection: selected,
              bookUrl: work,
              choiceId: server.id,
              page: page,
            )
          : api.wasmVideoResolve(
              dir: dir,
              selection: selected,
              bookUrl: work,
              choiceId: server.id,
              page: page,
              token: token,
              operationId: id,
              consent: true,
            ),
      cancel: (dir, id) => _cancelVideoResolution(dir, selected, id),
    );
  }

  // Both transports bind one immutable source, work and selected server above.
  @visibleForTesting
  Stream<List<PlaybackEdition>> videoOptionPages(
    String sourceId, {
    required Future<String> Function() directory,
    required Future<wire.VideoResolutionReview?> Function(String dir) plan,
    required Future<wire.VideoQualityPage> Function(
      String dir,
      int page,
      String? token,
      String operationId,
    )
    load,
    required Future<void> Function(String dir, String operationId) cancel,
    required Future<bool> Function(String sourceId, List<String> origins)
    approve,
  }) {
    // Mirror omnira_source_host::dependencies::MAX_EXTRACTORS. Rust also
    // counts offline delegates and independently bounds the complete chain.
    const maxReviews = 8;
    late final StreamController<List<PlaybackEdition>> batches;
    final generation = _accessGeneration;
    var stopped = false;
    String? pending;
    String? opened;
    bool current() => !stopped && generation == _accessGeneration;

    Future<void> read() async {
      try {
        if (!current()) return;
        final dir = opened = await directory();
        if (!current()) return;
        var review = await plan(dir);
        final tokens = <String>{};
        final sources = <String>{};
        for (var index = 0; index < 8 && current();) {
          final token = review?.token;
          if (index == 0 && review != null) {
            final origins = List<String>.unmodifiable(review.origins);
            if (review.sourceId.isEmpty ||
                review.sourceId.trim() != review.sourceId ||
                !_catalogToken.hasMatch(review.token) ||
                origins.isEmpty ||
                origins.any(
                  (origin) => origin.isEmpty || origin.trim() != origin,
                ) ||
                origins.toSet().length != origins.length) {
              throw const PlaybackFailure(PlaybackIssue.permission, null);
            }
            if (!await approve(review.sourceId, origins) || !current()) return;
            tokens.add(review.token);
            sources.add(review.sourceId);
          }
          final id = 'video.$_discoverySession.${++_discoverySequence}';
          if (token != null) pending = id;
          final wire.VideoQualityPage page;
          try {
            page = await load(dir, index, token, id);
          } catch (error) {
            pending = null;
            if (!current()) return;
            if (index != 0 ||
                token == null ||
                tokens.length >= maxReviews ||
                error.toString() != 'video.permission') {
              rethrow;
            }
            // An approved first page can cache a handoff. Planning is local:
            // never repeat the denied request, or downgrade to offline lookup.
            final next = await plan(dir);
            if (!current()) return;
            if (next == null ||
                next.sourceId == sourceId ||
                sources.contains(next.sourceId) ||
                tokens.contains(next.token)) {
              rethrow;
            }
            review = next;
            continue;
          }
          pending = null;
          if (!current()) return;
          final resolution = token == null ? null : (token: token, page: index);
          batches.add([
            for (final option in page.choices)
              // A child extractor needs a new plan. Its parent ticket can
              // only refresh a direct rendition of the parent response.
              _edition(option, lookup: option.deferred_ ? null : resolution),
          ]);
          if (!page.hasNextPage) return;
          // Let onData cancel the subscription before requesting another page.
          await Future<void>.value();
          index++;
        }
      } catch (error, stack) {
        if (current()) batches.addError(playbackAdapterFailure(error), stack);
      } finally {
        pending = null;
        unawaited(batches.close());
      }
    }

    batches = StreamController(
      onListen: () => unawaited(read()),
      onCancel: () async {
        stopped = true;
        final dir = opened;
        final id = pending;
        if (dir == null || id == null) return;
        await cancel(dir, id);
      },
    );
    return batches.stream;
  }

  @override
  Future<PlaybackEdition> previewVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    bool refresh = false,
  }) async {
    try {
      final dir = await _dir();
      final selected = wasmSelection(source);
      final lookup = choice.lookup;
      if (refresh && lookup != null) {
        final result = await api.wasmVideoResolve(
          dir: dir,
          selection: selected,
          bookUrl: book.toString(),
          choiceId: choice.id,
          page: lookup.page,
          token: lookup.token,
          operationId: 'renew.$_discoverySession.${++_discoverySequence}',
          consent: true,
        );
        final option = result.choices.singleWhere(
          (value) => value.id == choice.id,
        );
        return _edition(option, lookup: lookup);
      }
      return _edition(
        await api.wasmSourceVideoPreview(
          dir: dir,
          selection: selected,
          bookUrl: book.toString(),
          choiceId: choice.id,
        ),
        lookup: lookup,
      );
    } catch (error, stack) {
      _videoFailure(error, stack);
    }
  }

  @override
  Future<PlaybackLease> playVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    required bool consent,
  }) async {
    try {
      final dir = await _dir();
      final ticket = await api.wasmSourcePlayVideo(
        dir: dir,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        choiceId: choice.id,
        approvedHost: choice.host,
        consent: consent,
      );
      Future<T> guarded<T>(Future<T> Function() call) async {
        try {
          return await call();
        } catch (error, stack) {
          _videoFailure(error, stack);
        }
      }

      return PlaybackLease(
        ticket,
        () => guarded(() => api.closeVideo(ticket: ticket)),
        redirectOrigin: () =>
            guarded(() => api.videoRedirectOrigin(dir: dir, ticket: ticket)),
        redirectDecision: (origin, {required approved}) => guarded(
          () => api.videoRedirectDecision(
            dir: dir,
            ticket: ticket,
            origin: origin,
            approved: approved,
          ),
        ),
      );
    } catch (error, stack) {
      _videoFailure(error, stack);
    }
  }

  @override
  Future<List<CatalogField>> filterFields(Source source) async {
    try {
      final fields = await api.wasmSourceFilterFields(
        dir: await _dir(),
        selection: wasmSelection(source),
      );
      return [
        for (final field in fields)
          if (const {'select', 'text', 'toggle'}.contains(field.kind))
            (
              id: field.id,
              label: field.label,
              kind: field.kind,
              options: field.options,
              defaultToggle: field.defaultToggle,
            ),
      ];
    } catch (error, stack) {
      _fail(SourceOperation.browse, error, stack);
    }
  }

  @override
  Future<List<SourceFilterChoice>> filterChoices(Source source) async {
    try {
      final offered = await api.wasmSourceFilters(
        dir: await _dir(),
        selection: wasmSelection(source),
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
  }) => _withChallenge(SourceOperation.browse, source, () async {
    final dir = await _dir();
    if (cancelled?.call() == true) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    final search = query.trim();
    final listing = (order ?? source.orders.firstOrNull)?.id;
    if (search.isEmpty && listing == null) {
      throw const SourceFailure(SourceIssue.listUnavailable);
    }
    final wire.WasmBookPage result;
    if (choices.isNotEmpty) {
      result = await api.wasmSourceFilteredBooks(
        dir: dir,
        selection: wasmSelection(source),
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
        listingId: listing!,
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

  static int? _publicationStatus(String? label) {
    final normalized = label?.trim().toLowerCase();
    return switch (normalized) {
      'ongoing' => 1,
      'completed' => 2,
      'licensed' => 3,
      'publishing finished' => 4,
      'cancelled' || 'canceled' => 5,
      'hiatus' || 'on hiatus' => 6,
      _ => null,
    };
  }

  @override
  Future<BookInfoResult> bookInfo(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) => _withChallenge(
    SourceOperation.catalog,
    source,
    () async {
      final dir = await _dir();
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      final info = await api.wasmSourceBookDetails(
        dir: dir,
        sourceId: source.id,
        bookKey: book.url.toString(),
      );
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      if (info.coverUrl case final cover?) {
        _rememberCover(source, book.url, cover);
      }
      return (
        details: (
          book: (
            title: info.title.isEmpty ? book.title : info.title,
            author: info.author ?? book.author,
            url: book.url,
          ),
          summary: info.description ?? '',
          genres: info.genres.isEmpty ? null : info.genres,
          publicationStatus: _publicationStatus(info.status),
          chapters: const <RemoteChapter>[],
        ),
        chaptersKey: info.key.isEmpty ? book.url.toString() : info.key,
      );
    },
    cancelled: selection == null ? null : () => !selection.current(),
    whilePresented: selection?.whilePresented,
  );

  @override
  Future<ChapterBatch> chapterPage(
    Source source,
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  }) => _withChallenge(
    SourceOperation.catalog,
    source,
    () async {
      final dir = await _dir();
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      final result = await api.wasmSourceChapters(
        dir: dir,
        sourceId: source.id,
        bookKey: chaptersKey,
        page: page,
      );
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      return (
        chapters: <RemoteChapter>[
          for (final chapter in result.chapters)
            (
              title: chapter.title,
              uploadedAtMs: chapter.dateUpload?.toInt(),
              url:
                  Uri.tryParse(chapter.key) ?? source.base.resolve(chapter.key),
            ),
        ],
        hasNext: result.hasNextPage,
      );
    },
    cancelled: selection == null ? null : () => !selection.current(),
    whilePresented: selection?.whilePresented,
  );

  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  }) => _withChallenge(
    SourceOperation.catalog,
    source,
    () async {
      final dir = await _dir();
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      final result = await api.wasmSourceCatalog(
        dir: dir,
        sourceId: source.id,
        expectedSha256: source.sha256,
        bookKey: book.url.toString(),
      );
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      final info = result.info;
      if (info.coverUrl case final cover?) {
        _rememberCover(source, book.url, cover);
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
              url:
                  Uri.tryParse(chapter.url) ?? source.base.resolve(chapter.url),
            ),
        ],
      );
    },
    cancelled: selection == null ? null : () => !selection.current(),
    whilePresented: selection?.whilePresented,
  );

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) => _withChallenge(
    SourceOperation.read,
    source,
    () async {
      final dir = await _dir();
      if (selection?.current() == false) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      return _readChapter(dir, source, chapter);
    },
    cancelled: selection == null ? null : () => !selection.current(),
    whilePresented: selection?.whilePresented,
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

  SourcePreference _preference(wire.SourcePreference item) {
    final kind = switch (item.kind) {
      'switch' => SourcePreferenceKind.toggle,
      'group' => SourcePreferenceKind.group,
      'text' => SourcePreferenceKind.text,
      'choice' => SourcePreferenceKind.choice,
      'multi' => SourcePreferenceKind.multi,
      'slider' => SourcePreferenceKind.slider,
      'language' => SourcePreferenceKind.language,
      'region' => SourcePreferenceKind.region,
      'quality' => SourcePreferenceKind.quality,
      'server' => SourcePreferenceKind.server,
      'login' => SourcePreferenceKind.login,
      'secret' => SourcePreferenceKind.secret,
      _ => throw const SourcePreferenceFailure(
        SourcePreferenceIssue.unavailable,
      ),
    };
    final access =
        kind == SourcePreferenceKind.login ||
        kind == SourcePreferenceKind.secret;
    // The host resolves defaults and visibility. Missing fields are a
    // malformed snapshot, never a request to invent local defaults.
    final limit = item.limit;
    if (kind == SourcePreferenceKind.slider) {
      final min = item.min;
      final max = item.max;
      final step = item.step;
      final selected = int.tryParse(item.values.singleOrNull ?? '');
      if (min == null ||
          max == null ||
          step == null ||
          selected == null ||
          min >= max ||
          step < 1 ||
          (max - min) % step != 0 ||
          selected < min ||
          selected > max ||
          (selected - min) % step != 0) {
        throw const SourcePreferenceFailure(SourcePreferenceIssue.unavailable);
      }
    } else if ((kind == SourcePreferenceKind.text ||
            kind == SourcePreferenceKind.multi) &&
        (limit == null || limit < 1)) {
      throw const SourcePreferenceFailure(SourcePreferenceIssue.unavailable);
    } else if (kind == SourcePreferenceKind.toggle &&
        item.values.singleOrNull != 'true' &&
        item.values.singleOrNull != 'false') {
      throw const SourcePreferenceFailure(SourcePreferenceIssue.unavailable);
    }
    return (
      key: item.key,
      kind: kind,
      label: item.label,
      hint: item.hint,
      values: access
          ? const <String>[]
          : List<String>.unmodifiable(item.values),
      choices: List<SourcePreferenceChoice>.unmodifiable(
        item.choices.map((choice) => (key: choice.key, label: choice.label)),
      ),
      min: item.min,
      max: item.max,
      step: item.step,
      limit: item.limit,
      requiredValue: item.requiredValue,
      visible: item.visible,
      origin: item.origin,
    );
  }

  SourcePreferences _preferences(wire.SourcePreferences snapshot) => (
    version: snapshot.version,
    revision: snapshot.revision,
    items: List<SourcePreference>.unmodifiable(snapshot.items.map(_preference)),
  );

  Never _preferenceFailure(
    SourceOperation operation,
    Object error,
    StackTrace stack,
  ) {
    if (error is SourcePreferenceFailure) {
      Error.throwWithStackTrace(error, stack);
    }
    final issue = switch (error.toString()) {
      'source.preference.invalid' => SourcePreferenceIssue.invalid,
      'source.preference.stale' => SourcePreferenceIssue.stale,
      'source.preference.unavailable' => SourcePreferenceIssue.unavailable,
      _ => null,
    };
    if (issue == null) _fail(operation, error, stack);
    Error.throwWithStackTrace(SourcePreferenceFailure(issue, error), stack);
  }

  @override
  Future<SourcePreferences?> sourcePreferences(Source source) async {
    try {
      final result = await api.wasmSourcePreferences(
        dir: await _dir(),
        selection: wasmSelection(source),
      );
      return result == null ? null : _preferences(result);
    } catch (error, stack) {
      _preferenceFailure(SourceOperation.readSettings, error, stack);
    }
  }

  @override
  Future<SourcePreferences> editPreference(
    Source source, {
    required String revision,
    required String key,
    required List<String> values,
    required bool Function() approved,
  }) async {
    try {
      final directory = await _dir();
      if (!approved()) {
        throw const SourcePreferenceFailure(SourcePreferenceIssue.stale);
      }
      final result = await api.wasmSourceEditPreference(
        dir: directory,
        selection: wasmSelection(source),
        revision: revision,
        key: key,
        values: values,
      );
      onSessionChanged?.call(source.id);
      return _preferences(result);
    } catch (error, stack) {
      _preferenceFailure(SourceOperation.writeSettings, error, stack);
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
              expiresAtUnix: c.expiresAtUnix,
            ),
        ],
      );
      if (cookies.isNotEmpty) onSessionChanged?.call(sourceId);
    } catch (error, stack) {
      _fail(SourceOperation.cookies, error, stack);
    }
  }
}
