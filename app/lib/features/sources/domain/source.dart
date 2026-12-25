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

enum SourceOrder { popular, latest }

/// External Rust WebAssembly source installed by the user.
/// NextReader ships with zero hardcoded sources or repositories.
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
    this.canBrowse = true,
    this.canSearch = true,
  });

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

  String get versionLabel => version.toString();

  List<String> get effectiveOrigins =>
      origins.isNotEmpty ? origins : [base.origin];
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
    this.iconUrl,
    this.description = '',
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
  bool get installable =>
      abi == supportedWasmAbi &&
      release?.compatible != false &&
      release?.held != true;
  final String sha256;
  final String? iconUrl;
  final String description;
}

class WasmRepoIndex {
  const WasmRepoIndex({
    required this.repoVersion,
    required this.name,
    required this.sources,
    this.review,
  });

  final int repoVersion;
  final RepositoryReview? review;
  final String name;
  final List<WasmRepoEntry> sources;
  Iterable<WasmRepoEntry> get current =>
      sources.where((entry) => entry.release?.previous != true);
}

class LocalWasmPreview {
  const LocalWasmPreview({
    required this.id,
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

/// Validates cover URLs against the source's approved origins or cover CDN origins.
Uri sourceCover(Source source, String raw) {
  final uri = sourceUrl(raw, base: source.base);
  final allowed = {...source.effectiveOrigins, ...source.coverOrigins};
  if (!allowed.contains(uri.origin)) {
    throw const FormatException('Unapproved cover image origin.');
  }
  return uri;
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
