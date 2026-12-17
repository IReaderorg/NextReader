class SourceFailure implements Exception {
  const SourceFailure(this.message);
  final String message;

  @override
  String toString() => message;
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
    this.details,
  });

  final String id;
  final String name;
  final Uri base;
  final String language;
  final int version;
  final CatalogRules? browse;
  final CatalogRules? search;
  final String? summary;
  final String? toc;
  final ChapterRules chapters;
  final String content;
  final ExtensionListing? edition;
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

/// Metadata identifies an edition. Only locally reviewed rules may run.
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
  final String? initializer;

  /// Paths relative to the index for IReader, absolute URLs for LNReader.
  final List<Uri> files;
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
