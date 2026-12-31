import 'dart:typed_data';

import 'book_page_actions.dart';
import 'public_book_page.dart';
import 'registry.dart';
import 'source.dart';
import 'source_accounts.dart' show SourceAccountInfo;
import 'webview_handoff.dart';

typedef SourceSetting = ({String key, String value});

typedef UserAgentConfig = ({
  String defaultUserAgent,
  String? globalUserAgent,
  String? sourceUserAgent,
  String effectiveUserAgent,
});

/// Read and update per-source or global HTTP/WebView User-Agent overrides.
abstract interface class SourceUserAgentControls {
  Future<UserAgentConfig> userAgentConfig({String? sourceId});
  Future<UserAgentConfig> setUserAgent({String? sourceId, String? userAgent});
}

typedef BookCacheStats = ({int bookCount, int totalBytes});

/// Inspect or clear persisted streamed book snapshots without touching cookies.
abstract interface class SourceBookCacheControls {
  Future<BookCacheStats> bookCacheStats({bool clear = false});
}

typedef CoverCacheStats = ({int fileCount, int totalBytes});

/// Inspect or clear cached browse/disk cover images without touching cookies or library covers.
abstract interface class SourceCoverCacheControls {
  Future<CoverCacheStats> coverCacheStats({bool clear = false});
}

typedef UpdateCacheStats = ({int fileCount, int totalBytes});

/// Inspect or clear cached verified app update packages (APK/ZIP).
abstract interface class SourceUpdateCacheControls {
  Future<UpdateCacheStats> updateCacheStats({bool clear = false});
}

/// Optional cached repository index reader that serves locally cached indexes
/// before hitting GitHub over the network.
abstract interface class CachedRepositoryReader {
  Future<WasmRepoIndex> fetchRepositoryIndexCached(Uri url);
}

/// Session controls expose neither raw cookie values nor cached content.
abstract interface class SourceSessionControls {
  Future<String> hostUserAgent();
  Future<void> clearSession(Source source, {required bool Function() approved});
}

/// A platform may complete a site visit itself, or request an isolated
/// native browsing route. Only the host can authorize a session return.
enum SiteVisit { nativeBrowser, cancelled, completed, chapterFetched }

typedef SiteLabels = ({
  String back,
  String reload,
  String close,
  String confirm,
  String fetch,
  String consent,
});

abstract interface class SourceSiteAccess {
  Future<SiteVisit> visitSite(
    Source source, {
    required bool recoverSession,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  });
}

/// A live visit is bound to the selected library link. It cannot replace
/// that link or submit a form or page on the reader's behalf.
abstract interface class SourceBookSiteAccess {
  Future<SiteVisit> visitBookSite(
    Source source,
    BookPageTarget target, {
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  });
}

/// A public page can be viewed without authorizing a capture. A linked
/// book may additionally expose its declared, reviewable page actions.
typedef BookSiteFetch = ({
  String label,
  Future<WebViewChallengeSolution?> Function() open,
  void Function(PublicBookPagePort port, PublicBookPage page) received,
});

typedef ChapterSiteFetch = ({
  String label,
  Future<WebViewChallengeSolution?> Function() open,
  void Function(String text) received,
});

abstract interface class SourcePageSiteAccess {
  Future<SiteVisit> visitPage(
    Source source,
    Uri page, {
    BookPageTarget? book,
    int? chapterIndex,
    BookSiteFetch? fetch,
    ChapterSiteFetch? chapterFetch,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  });
}

/// Readback never carries a cookie, token or replacement credential.
typedef SourceRequestAccess = ({
  String origin,
  bool canWrite,
  bool canUseCookies,
  bool canUseToken,
  SourceAccountInfo? account,
  bool canReadEvents,
  bool canReadSockets,
  bool sockets,
  bool events,
  bool writes,
  bool cookies,
  bool hasToken,
});

/// The opaque review covers all declared account fields, including scopes.
bool sameSourceRequest(SourceRequestAccess a, SourceRequestAccess b) =>
    a.origin == b.origin &&
    a.canWrite == b.canWrite &&
    a.canUseCookies == b.canUseCookies &&
    a.canUseToken == b.canUseToken &&
    a.canReadEvents == b.canReadEvents &&
    a.canReadSockets == b.canReadSockets &&
    a.sockets == b.sockets &&
    a.account?.review == b.account?.review &&
    a.account?.connected == b.account?.connected &&
    a.account?.canRenew == b.account?.canRenew &&
    a.events == b.events &&
    a.writes == b.writes &&
    a.cookies == b.cookies &&
    a.hasToken == b.hasToken;

abstract interface class SourceRequestControls
    implements SourceSessionControls {
  Future<List<SourceRequestAccess>> requestAccess(Source source);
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
  });
  Future<void> revokeWebsiteAccess({bool preservePrompt = false});
}

/// Optional, bounded artwork from the Rust host. Installed icons are local.
/// Missing, stale or unavailable artwork keeps the source monogram.
abstract interface class SourceArtwork {
  Future<Uint8List?> sourceIcon(Source source);
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry);
}

/// Package selection is explicit. Never infer a variant from origin or language.
abstract interface class VariantInstaller {
  Future<List<LocalWasmPreview>> inspectVariants(Uint8List bytes);
  Future<Source> installVariant(
    LocalWasmPreview preview, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  });
}

/// Unified contract for external Rust WebAssembly source management and execution.
/// Native platforms delegate to `omnira_source_host` (`wasmi`) via FFI;
/// the Chrome preview uses an empty in-memory stub with zero hardcoded sources.
abstract interface class WasmSourceBackend
    implements SourceRepository, WasmSourceActions, OrderedCatalog {
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url);
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes);
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  });
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  });
  Future<Uint8List> fetchCover(Source source, Uri image);
  Future<List<SourceSetting>> getSettings(String sourceId);
  Future<void> setSetting(String sourceId, String key, String value);
  Future<void> mergeCookies(String sourceId, List<HarvestedCookie> cookies);
}
