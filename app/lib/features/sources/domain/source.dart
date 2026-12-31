import 'repositories/releases.dart';

/// A presentation-safe reason. Never retain provider text in the UI.
enum SourceIssue {
  unavailable,
  invalidSource,
  network,
  idMismatch,
  metadataMismatch,
  changed,
  disabled,
  locked,
  content,
  illustratedChapter,
  noMatch,
  busy,
  rating,
  origin,
  downgrade,
  invalidLink,
  listUnavailable,
  noSelection,
  copyLimit,
  fileLimit,
  verification,
  nativeVerification,
  cancelled,
  preview,
  visibility,
  noLink,
  chapterMissing,
  removeUnavailable,
  backupMissing,
  migrationTarget,
  migrationSearch,
  migrationMatch,
  migrationApply,
  migrationLoad,
  readChapter,
  repoName,
  repoRead,
  repoSave,
  repoLimit,
  repoDuplicate,
  repoChanged,
  repoBusy,
  repoUnavailable,
  settingsRead,
  settingsSave,
  repoFetch,
  releaseInvalid,
  releaseSignature,
  releaseIntegrity,
  releaseExpired,
  releaseLimit,
  releaseIncompatible,
  releaseUnavailable,
  originReplacement,
  catalogLimit,
  catalogInvalid,
  catalogVerification,
  catalogLibrary,
  pageUnavailable,
  authentication,
  verificationRequired,
  rateLimited,
  removed,
  contentUnavailable,
  subscription,
  region,
  staleModule,
  invalidResponse,
  expired,
  unsupportedFormat,
  permissionDenied,
  incompatible,
  rollbackUnavailable,
  rollbackInvalid,
  rollbackUnverified,
  accessInvalid,
  timeout,
  limit,
  selectionRequired,
  dependencyConflict,
}

enum SourceOperation {
  validation,
  load,
  enable,
  uninstall,
  repository,
  inspect,
  install,
  installLocal,
  browse,
  catalog,
  read,
  cover,
  readSettings,
  writeSettings,
  verify,
  cookies,
  diagnostics,
  repositoryRead,
  repositorySave,
  visibility,
  rollback,
  access,
  discovery,
}

final class SourceFailure implements Exception {
  const SourceFailure(
    this.issue, {
    this.operation = SourceOperation.validation,
    this.cause,
  });

  final SourceIssue issue;
  final SourceOperation operation;
  // For the adapter boundary only. Can contain request data or credentials.
  final Object? cause;

  static SourceIssue reason(Object? error) =>
      error is SourceFailure ? error.issue : SourceIssue.unavailable;

  @override
  String toString() => 'source.${operation.name}.${issue.name}';
}

const int supportedWasmAbi = 1;
const int maxWasmFileBytes = 8 * 1024 * 1024;

/// Each feed retains the identifier declared by its guest. The standard
/// orders keep the existing localized labels and old-install defaults.
final class SourceOrder {
  const SourceOrder.listing(this.id, this.label);

  static const popular = SourceOrder.listing('popular', 'Popular');
  static const latest = SourceOrder.listing('latest', 'Latest');
  static const values = [popular, latest];

  final String id;
  final String label;

  @override
  bool operator ==(Object other) => other is SourceOrder && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// External Rust WebAssembly source installed by the user.
/// Omnira ships with zero hardcoded sources or repositories.
class Source {
  const Source({
    required this.id,
    required this.name,
    required this.base,
    required this.language,
    required this.version,
    this.adult = false,
    this.sha256 = '',
    this.origins = const [],
    this.coverOrigins = const [],
    this.description = '',
    this.orders = const [SourceOrder.popular, SourceOrder.latest],
    bool canBrowse = true,
    bool canSearch = true,
    this.extractor = false,
    this.extractorOnly = false,
    this.metadataOnly = false,
    this.supportedTypes = const [],
    this.healthState,
    bool? supportsContent,
    bool? supportsPlayback,
    bool? supportsDiscovery,
  }) : canBrowse = canBrowse && !extractorOnly,
       canSearch = canSearch && !extractorOnly,
       mayHaveContent = !extractorOnly && supportsContent != false,
       mayHavePlayback = !extractorOnly && supportsPlayback != false,
       mayHaveDiscovery = !extractorOnly && supportsDiscovery != false;

  final String id;
  final String name;
  final Uri base;
  final String language;
  final int version;
  final bool adult;
  final String sha256;
  final List<String> origins;
  final List<String> coverOrigins;
  final String description;
  final List<SourceOrder> orders;
  final bool canBrowse;
  final bool canSearch;
  final bool extractor;
  final bool extractorOnly;
  final bool metadataOnly;
  // Display metadata only. Use the negotiated capabilities for operations.
  final List<String> supportedTypes;
  final String? healthState;

  // Unknown on older installs. Only skip a probe when a reviewed capability
  // is absent. Every permitted action still passes through the engine.
  final bool mayHaveContent;
  final bool mayHavePlayback;
  final bool mayHaveDiscovery;

  // A routing hint only. The installed guest and the current origin grants
  // still decide whether the requested chapter can be opened.
  bool get illustratedOnly =>
      supportedTypes.isNotEmpty &&
      supportedTypes.every(
        (kind) => const {
          'comic',
          'comics',
          'manga',
          'manhwa',
          'manhua',
          'webtoon',
          'cbz',
        }.contains(kind),
      );

  bool get prefersStrip =>
      supportedTypes.contains('manhwa') || supportedTypes.contains('webtoon');

  String get versionLabel => version.toString();

  List<String> get effectiveOrigins =>
      origins.isNotEmpty ? origins : [base.origin];

  /// True only when both [base] and [url] are `http`/`https` URIs with a host
  /// and matching origin. Never throws [StateError] on relative or non-HTTP URIs.
  bool sameOrigin(Uri url) =>
      (base.isScheme('http') || base.isScheme('https')) &&
      base.host.isNotEmpty &&
      (url.isScheme('http') || url.isScheme('https')) &&
      url.host.isNotEmpty &&
      url.origin == base.origin;

  /// The installed origin is the only entry point for a manual visit. Error
  /// text, titles, links and the path or query of a book cannot set this URL.
  Uri? get website {
    try {
      final root = sourceUrl(base.toString());
      if (root.authority.contains('@') ||
          !effectiveOrigins.contains(root.origin)) {
        return null;
      }
      return Uri.parse(root.origin);
    } on FormatException {
      return null;
    }
  }
}

/// A catalog entry from a legacy preview or a reviewed repository.
class WasmRepoEntry {
  const WasmRepoEntry({
    required this.id,
    required this.name,
    required this.language,
    required this.version,
    required this.abi,
    required this.adult,
    required this.origins,
    required this.coverOrigins,
    required this.wasmUrl,
    required this.sha256,
    this.release,
    this.supportedTypes = const [],
    this.extractorOnly = false,
    this.dependencyPlan = const [],
    this.iconUrl,
    this.description = '',
    this.cachedOnly = false,
    this.childIndexUrl,
  });

  final String id;
  final String name;
  final String language;
  final int version;
  final int abi;
  final bool adult;
  final List<String> origins;
  final List<String> coverOrigins;
  final String wasmUrl;
  final RepositoryRelease? release;

  /// A retained listing is display-only until the host revalidates its index.
  final bool cachedOnly;

  /// Host-provided contributing index, for exact display deduplication only.
  /// All actions, including review, remain bound to the user's original pin.
  final String? childIndexUrl;
  final List<String> supportedTypes;

  /// True for provider-only / extractor-only helper modules (e.g. movie/video
  /// stream extractors) that should be bundled automatically and hidden from
  /// the user-facing source list.
  final bool extractorOnly;

  bool get isVideoSource => supportedTypes.any(
    (type) => type == 'movie' || type == 'series' || type == 'anime',
  );

  final List<RepositoryMember> dependencyPlan;
  bool get requiresAdultAccess =>
      adult || dependencyPlan.any((member) => member.nsfw);
  bool get installable =>
      !cachedOnly &&
      abi == supportedWasmAbi &&
      release?.compatible != false &&
      release?.held != true &&
      (dependencyPlan.isEmpty || release != null);
  final String sha256;
  final String? iconUrl;
  final String description;

  WasmRepoEntry _retained() => cachedOnly
      ? this
      : WasmRepoEntry(
          id: id,
          name: name,
          language: language,
          version: version,
          abi: abi,
          adult: adult,
          origins: origins,
          coverOrigins: coverOrigins,
          wasmUrl: '',
          sha256: sha256,
          release: release,
          supportedTypes: supportedTypes,
          extractorOnly: extractorOnly,
          dependencyPlan: dependencyPlan,
          description: description,
          cachedOnly: true,
          childIndexUrl: childIndexUrl,
        );
}

/// Collects all package IDs referenced as dependencies/providers by any entry
/// in a repository catalog.
Set<String> collectRepositoryDependencyIds(Iterable<WasmRepoEntry> entries) {
  final ids = <String>{};
  for (final entry in entries) {
    if (entry.release case final release?) {
      ids.addAll(release.dependencies);
    }
    for (final member in entry.dependencyPlan) {
      ids.add(member.id);
    }
  }
  return ids;
}

/// True when a repository entry is a provider-only / extractor-only helper
/// module that should not be shown as a standalone source in the list.
bool isProviderOnlyEntry(
  WasmRepoEntry entry, {
  bool installedExtractorOnly = false,
  Set<String> dependencyIds = const {},
}) =>
    entry.extractorOnly ||
    installedExtractorOnly ||
    dependencyIds.contains(entry.id);

/// Companion provider entries in the same repository that should be installed
/// automatically alongside [target]:
/// 1. Any legacy `release.dependencies` entries not covered by `dependencyPlan`.
/// 2. Any provider-only entries sharing the same `.wasm` bundle (`sha256`).
/// 3. For movie/series/anime sources, all other installable provider-only
///    entries in the same repository so video playback works out of the box.
({List<WasmRepoEntry> before, List<WasmRepoEntry> after}) companionProvidersFor(
  WasmRepoEntry target,
  Iterable<WasmRepoEntry> siblings, {
  required Set<String> dependencyIds,
  required bool Function(WasmRepoEntry entry) isProvider,
  required bool Function(WasmRepoEntry entry) isAlreadyCurrent,
}) {
  final plannedIds = {for (final m in target.dependencyPlan) m.id};
  final declaredDeps = {
    if (target.release case final release?) ...release.dependencies,
  };
  final before = <WasmRepoEntry>[];
  final after = <WasmRepoEntry>[];
  final seen = <String>{target.id};
  for (final sibling in siblings) {
    if (!seen.add(sibling.id)) continue;
    if (plannedIds.contains(sibling.id) || !sibling.installable) continue;
    if (isAlreadyCurrent(sibling)) continue;
    if (declaredDeps.contains(sibling.id)) {
      before.add(sibling);
      continue;
    }
    if (!isProvider(sibling)) continue;
    final sameBundle =
        target.sha256.isNotEmpty && sibling.sha256 == target.sha256;
    if (sameBundle || target.isVideoSource) {
      after.add(sibling);
    }
  }
  return (before: before, after: after);
}

class WasmRepoIndex {
  const WasmRepoIndex({
    required this.repoVersion,
    required this.name,
    required this.sources,
    this.review,
    this.indexCount = 1,
    this.partial = false,
  });

  final int repoVersion;
  final RepositoryReview? review;
  final int indexCount;
  final bool partial;
  final String name;
  final List<WasmRepoEntry> sources;
  Iterable<WasmRepoEntry> get current =>
      sources.where((entry) => entry.release?.previous != true);

  WasmRepoIndex withSources(List<WasmRepoEntry> entries) => WasmRepoIndex(
    repoVersion: repoVersion,
    name: name,
    review: review,
    indexCount: indexCount,
    partial: partial,
    sources: entries,
  );

  /// A failed root refresh invalidates every action, including on a review
  /// opened later from the repository list. Retain its attribution and labels.
  WasmRepoIndex retained() => WasmRepoIndex(
    repoVersion: repoVersion,
    name: name,
    review: review,
    indexCount: indexCount,
    partial: true,
    sources: [for (final entry in sources) entry._retained()],
  );
}

class LocalWasmPreview {
  const LocalWasmPreview({
    required this.id,
    this.supportedTypes = const [],
    required this.name,
    required this.language,
    required this.version,
    required this.adult,
    required this.baseUrls,
    required this.description,
    required this.sha256,
    required this.bytes,
  });

  final String id;
  final String name;
  final String language;
  final int version;
  final bool adult;
  final List<String> baseUrls;
  final List<String> supportedTypes;
  final String description;
  final String sha256;
  final List<int> bytes;
}

/// Validates public HTTPS URLs. Optionally requires exact origin match.
Uri sourceUrl(String raw, {Uri? base, Uri? origin}) {
  if (raw.isEmpty || raw.length > 4096 || raw.contains('\\')) {
    throw const FormatException('Invalid link.');
  }
  final uri = (base?.resolve(raw) ?? Uri.parse(raw)).removeFragment();
  final host = uri.host;
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      !RegExp(r'^(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,63}$').hasMatch(host) ||
      const [
        '.local',
        '.internal',
        '.localhost',
        '.lan',
        '.home',
        '.home.arpa',
        '.onion',
      ].any(host.endsWith) ||
      (origin != null && uri.origin != origin.origin)) {
    throw const FormatException('Use the approved HTTPS origin.');
  }
  return uri;
}

/// Validates cover URLs as public HTTPS artwork locations.
/// Automatically upgrades `http://` cover URLs to `https://` and normalizes
/// uppercase hostnames so legacy/CDN cover links load cleanly.
Uri sourceCover(Source source, String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 4096 || trimmed.contains('\\')) {
    throw const FormatException('Invalid link.');
  }
  var resolved = source.base.resolve(trimmed).removeFragment();
  if (resolved.scheme == 'http') {
    resolved = resolved.replace(
      scheme: 'https',
      port: resolved.port == 80 ? 443 : resolved.port,
    );
  }
  final host = resolved.host.toLowerCase();
  if (resolved.scheme != 'https' ||
      resolved.userInfo.isNotEmpty ||
      resolved.port < 1 ||
      resolved.port > 65535 ||
      !RegExp(r'^(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,63}$').hasMatch(host) ||
      const [
        '.local',
        '.internal',
        '.localhost',
        '.lan',
        '.home',
        '.home.arpa',
        '.onion',
      ].any(host.endsWith)) {
    throw const FormatException('Use the approved HTTPS origin.');
  }
  return host == resolved.host ? resolved : resolved.replace(host: host);
}

typedef RemoteBook = ({String title, String author, Uri url});
typedef RemoteChapter = ({String title, Uri url, int? uploadedAtMs});
typedef BookDetails = ({
  List<String>? genres,
  RemoteBook book,
  String summary,
  int? publicationStatus,
  List<RemoteChapter> chapters,
});
typedef CatalogTarget = ({int bookId, int revision});
typedef SaveSelection = Future<void> Function(
  Source source,
  BookDetails details,
  List<RemoteChapter> selection, {
  CatalogTarget? existing,
});

typedef SavedChapter = ({String title, String text});
typedef SaveBook = Future<void> Function(
  String title,
  String author,
  List<SavedChapter> chapters,
);

abstract interface class Catalog {
  Future<List<RemoteBook>> browse(Source source, String query, int page);
  Future<BookDetails> details(Source source, RemoteBook book);
  Future<String> read(Source source, RemoteChapter chapter);
}

/// The requesting route must be in front to start or resume a read. Its own
/// verification page may cover it while the same selection remains active.
typedef CatalogSelection = ({
  bool Function() current,
  bool Function() whilePresented,
});

/// Catalogs that can interrupt a foreground read for user verification.
/// Simple and offline catalogs keep the original [Catalog] contract.
abstract interface class ScopedCatalog implements Catalog {
  @override
  Future<BookDetails> details(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  });

  @override
  Future<String> read(
    Source source,
    RemoteChapter chapter, {
    CatalogSelection? selection,
  });
}

typedef ChapterBatch = ({List<RemoteChapter> chapters, bool hasNext});
typedef BookInfoResult = ({BookDetails details, String chaptersKey});

/// Optional progressive catalog that fetches book details first and streams
/// chapter pages incrementally so large books open immediately.
abstract interface class ProgressiveCatalog implements ScopedCatalog {
  Future<BookInfoResult> bookInfo(
    Source source,
    RemoteBook book, {
    CatalogSelection? selection,
  });

  Future<ChapterBatch> chapterPage(
    Source source,
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  });
}

/// Optional durable parsed book cache backed by the Rust engine so reopening
/// unsaved books is instant even after restarting the app.
abstract interface class PersistentBookCache {
  Future<BookDetails?> loadCachedBook(Source source, RemoteBook book);
  Future<void> storeCachedBook(Source source, BookDetails details);
  Future<void> invalidateCachedBook(Source source, Uri bookUrl);
}

/// One attempt only. Never opens a challenge or requests new permissions.
abstract interface class QuietChapterCatalog {
  Future<String?> readQuietly(
    Source source,
    RemoteChapter chapter,
    Future<bool> Function() mayStart,
  );
}

typedef SourceFilterChoice = ({String id, String label, List<String> options});
typedef CatalogPage = ({List<RemoteBook> books, bool hasNext});

typedef CatalogField = ({
  String id,
  String label,
  String kind,
  List<String> options,
  bool? defaultToggle,
});

/// Field definitions are obtained offline. Values only travel with a submitted query.
abstract interface class CatalogFilterFields implements FilteredCatalog {
  Future<List<CatalogField>> filterFields(Source source);
}

/// Optional capability of an installed guest. Each choice belongs to the
/// current source. Other catalog adapters can continue offering order alone.
abstract interface class FilteredCatalog implements OrderedCatalog {
  Future<List<SourceFilterChoice>> filterChoices(Source source);

  /// Preserve the guest's last-page signal even when no choices are selected.
  Future<CatalogPage> browsePage(
    Source source,
    String query,
    int page, {
    required SourceOrder? order,
    required Map<String, String> choices,
    required bool Function() cancelled,
  });
}

abstract interface class OrderedCatalog implements Catalog {
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  );
}
