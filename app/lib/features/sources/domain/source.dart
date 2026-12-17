class SourceFailure implements Exception {
  const SourceFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

Uri scriptEndpoint(String raw, {bool grant = false}) {
  if (raw.length > 4096 ||
      !raw.startsWith('https://') ||
      RegExp(r'[\s\\#\x00-\x1f\x7f]').hasMatch(raw)) {
    throw const FormatException('Unapproved script endpoint.');
  }
  final uri = sourceUrl(raw);
  final authority = raw.substring(8).split(RegExp(r'[/?]')).first;
  if (authority != uri.host ||
      uri.host.length > 253 ||
      uri.host
          .split('.')
          .any((label) => label.length > 63 || label.endsWith('-')) ||
      uri.host.endsWith('.onion') ||
      uri.host.endsWith('.home.arpa') ||
      grant && uri.origin != raw) {
    throw const FormatException('Unapproved script endpoint.');
  }
  return uri;
}

/// A book identity can contain opaque extension keys. It must never become
/// an image request, even via a relative URL or an encoded path separator.
Uri sourceCover(Source source, String raw) {
  if (source.script == null) return sourceUrl(raw, origin: source.base);
  const invalid = FormatException('Unapproved extension image.');
  if (raw.isEmpty ||
      raw.length > 4096 ||
      RegExp(r'[\s\\#\x00-\x1f\x7f]').hasMatch(raw)) {
    throw invalid;
  }
  final uri = scriptEndpoint(source.base.resolve(raw).toString());
  if (uri.origin != source.base.origin ||
      !source.script!.origins.contains(uri.origin) ||
      uri.pathSegments.any(
        (segment) =>
            segment == '.nextreader' ||
            segment.contains('/') ||
            segment.contains('\\') ||
            segment.contains('%'),
      )) {
    throw invalid;
  }
  return uri;
}

/// Immutable authority for one reviewed script. Never parsed from repository JSON.
final class ScriptIdentity {
  ScriptIdentity({
    required this.sha256,
    required this.size,
    required this.url,
    required List<String> origins,
  }) : origins = List.unmodifiable(origins) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256) ||
        size < 1 ||
        size > maxBytes ||
        scriptEndpoint(url.toString()) != url ||
        origins.isEmpty ||
        origins.length > maxOrigins ||
        origins.toSet().length != origins.length ||
        origins.any(
          (origin) => scriptEndpoint(origin, grant: true).origin != origin,
        )) {
      throw const FormatException('Invalid extension identity or sites.');
    }
  }
  static const maxBytes = 3 * 1024 * 1024;
  static const maxOrigins = 32;
  final String sha256;
  final int size;
  final Uri url;
  final List<String> origins;
}

enum SourceOrder {
  latest,
  popular,
  trending,
  newest,
  views,
  rating,
  alphabetical,
  completed,
  weeklyPopular,
  risingStars,
  writathon,
  all,
}

class Source {
  const Source({
    required this.id,
    required this.name,
    required this.base,
    required this.language,
    required this.version,
    required this.browse,
    required this.search,
    required this.summary,
    required this.toc,
    required this.chapters,
    required this.content,
    this.edition,
    this.script,
    this.details,
    this.orders = const [],
  });

  factory Source.scripted(
    ExtensionListing listing,
    ScriptIdentity identity, {
    Uri? repository,
  }) {
    if (listing.scriptUrl(repository) != identity.url) {
      throw const FormatException(
        'The downloaded file does not match the selected edition.',
      );
    }
    return Source(
      id: listing.id,
      name: listing.name,
      language: listing.language,
      version: listing.code ?? 1,
      base: Uri.parse(identity.origins.first),
      edition: listing,
      script: identity,
      orders: const [SourceOrder.popular, SourceOrder.latest],
      browse: null,
      search: null,
      summary: null,
      toc: null,
      chapters: const ChapterRules('chapters', 'name', 'path', false),
      content: 'parseChapter',
    );
  }

  bool get canSearch => script != null || search != null;
  bool get canBrowse => script != null || browse != null;

  final String id;
  final String name;
  final Uri base;
  final String language;
  final int version;

  /// Only the source defines these choices. The first is the default listing.
  final List<SourceOrder> orders;
  final CatalogRules? browse;
  final CatalogRules? search;
  final String? summary;
  final String? toc;
  final ChapterRules chapters;
  final String content;
  final ExtensionListing? edition;
  final ScriptIdentity? script;
  final DetailRules? details;

  String get versionLabel => edition?.version ?? version.toString();
}

class CatalogRules {
  const CatalogRules(
    this.url,
    this.items,
    this.title,
    this.link,
    this.author, {
    this.localSearch = false,
    this.resultLimit = 250,
  });
  final String url;
  final String items;
  final String title;
  final String link;
  final String? author;
  final bool localSearch;
  final int resultLimit;

  bool get paginated => url.contains('{page}');

  String request(String query, int page) => url
      .replaceAll('{page}', page.toString())
      .replaceAll('{query}', Uri.encodeComponent(query));
}

class DetailRules {
  const DetailRules(this.title, {this.author, this.byline});
  final String title;
  final String? author;
  final String? byline;
}

class ChapterRules {
  const ChapterRules(
    this.items,
    this.title,
    this.link,
    this.reverse, {
    this.nextWithinBook,
  });
  final String items;
  final String title;
  final String link;
  final bool reverse;
  final String? nextWithinBook;
}

enum ExtensionFormat { ireader, lnreader, ireaderJs }

/// The IReader Kotlin bridge is registered by a named, exported initializer.
bool isIReaderJsEntry(String id, String? initializer) =>
    initializer != null &&
    RegExp(r'^init[A-Za-z_][A-Za-z0-9_]{0,123}$').hasMatch(initializer) &&
    RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(id) &&
    BigInt.parse(id).bitLength <= 63;

class ExtensionListing {
  const ExtensionListing({
    required this.format,
    required this.id,
    required this.packageName,
    required this.name,
    required this.version,
    required this.language,
    required this.files,
    this.code,
    this.adult = false,
    this.websiteHint,
    this.initializer,
  });

  final ExtensionFormat format;

  /// Signed 64-bit source ID as decimal text, including in a browser.
  final String id;

  /// Keep the original plugin ID too. Different LNReader IDs can hash alike.
  final String packageName;
  final String name;
  final String version;
  final String language;
  final int? code;
  final bool adult;
  final String? websiteHint;
  final String? initializer;

  /// Paths relative to the index for IReader, absolute URLs for LNReader.
  final List<Uri> files;

  /// Relative bundle names are resolved beside the index that supplied them.
  Uri scriptUrl(Uri? repository) {
    if (files.length == 1) {
      final file = files.single;
      if (format == ExtensionFormat.lnreader &&
          file.isAbsolute &&
          file.path.endsWith('.js')) {
        return sourceUrl(file.toString());
      }
      if (format == ExtensionFormat.ireaderJs &&
          isIReaderJsEntry(id, initializer) &&
          repository != null &&
          !file.isAbsolute &&
          !file.hasAuthority &&
          file.pathSegments.length == 1 &&
          file.path.endsWith('.js')) {
        return sourceUrl(file.toString(), base: repository, origin: repository);
      }
    }
    throw const FormatException(
      'Open the original HTTPS repository to select this script.',
    );
  }
}

typedef SourceBatch = ({
  List<Source> sources,
  List<ExtensionListing> extensions,
  int rejected,
});

/// Only public HTTPS hostnames on the default port. Links must stay on
/// the source origin approved at install time, including redirects.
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
      ].any(host.endsWith) ||
      (origin != null && uri.origin != origin.origin)) {
    throw const FormatException('Use the approved HTTPS origin.');
  }
  return uri;
}

typedef RemoteBook = ({String title, String author, Uri url});
typedef RemoteChapter = ({String title, Uri url});
typedef BookDetails = ({
  RemoteBook book,
  String summary,
  List<RemoteChapter> chapters,
});
typedef SaveSelection = Future<void> Function(
  Source source,
  BookDetails details,
  List<RemoteChapter> selection,
);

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

abstract interface class OrderedCatalog implements Catalog {
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  );
}
