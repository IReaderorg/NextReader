import '../../domain/source.dart';

/// Only constants pinned against the publisher snapshot can construct this recipe.
final class PortSite {
  const PortSite(
    this.id,
    this.name,
    this.language,
    this.code,
    this.host, [
    this.archive = 'novel',
  ]);
  final String id, name, language, host, archive;
  final int code;

  bool matches(ExtensionListing entry, {bool adult = false}) {
    final version = '2.$code';
    final file = 'ireader-$language-${name.toLowerCase()}-v$version';
    return entry.adult == adult &&
        entry.format == ExtensionFormat.ireader &&
        entry.id == id &&
        entry.name == name &&
        entry.language == language &&
        entry.code == code &&
        entry.version == version &&
        entry.files.length == 2 &&
        entry.files.first.toString() == 'apk/$file.apk' &&
        entry.files.last.toString() == 'jar/$file.jar';
  }
}

class AttributeCatalog extends CatalogRules {
  const AttributeCatalog(
    String url,
    String items,
    String link, {
    this.attribute = 'title',
    this.maxPage,
    this.first,
    String? titleSelector,
  }) : super(url, items, titleSelector ?? link, link, null);
  final String? attribute;
  final String? first;
  final int? maxPage;
  @override
  String request(String query, int page) {
    if (page < 1 || maxPage != null && page > maxPage!) {
      throw const SourceFailure('Outside the supported page range.');
    }
    if (first != null && page == 1) {
      return first!.replaceAll('{query}', Uri.encodeComponent(query));
    }
    return super.request(query, page);
  }
}

final class AttributeAuthor extends DetailRules {
  const AttributeAuthor(super.title, String author) : super(author: author);
}

final class AttributeChapters extends ChapterRules {
  const AttributeChapters(
    String items, {
    this.nestedTitle,
    this.unique = false,
    bool reverse = false,
  }) : super(items, 'self', 'self', reverse);
  final String? nestedTitle;
  final bool unique;
}

/// Alternative listing rules belong to a single immutable installation.
abstract base class OrderedSource extends Source {
  OrderedSource({
    required super.id,
    required super.name,
    required super.language,
    required super.version,
    required super.base,
    required super.edition,
    required Map<SourceOrder, CatalogRules> listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.toc,
    required super.chapters,
    required super.content,
  }) : listings = Map.unmodifiable(listings),
       super(
         browse: listings.values.first,
         orders: List.unmodifiable(listings.keys),
       );
  final Map<SourceOrder, CatalogRules> listings;

  /// Resolve optional publisher fields. A placeholder such as "#cover" must
  /// not turn into a network request to the installation's home page.
  Uri? publicLink(Object? value, {Uri? current, bool rejectFragments = false}) {
    if (value is! String) return null;
    final raw = value.trim();
    if (raw.isEmpty ||
        raw.startsWith('#') ||
        rejectFragments && raw.contains('#')) {
      return null;
    }
    try {
      return sourceUrl(raw, base: current ?? base, origin: base);
    } on FormatException {
      return null;
    }
  }
}

bool validBookId(String value) => RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(value);

typedef ChapterSlice = ({List<RemoteChapter> chapters, Uri? next, int? total});
