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

  bool matches(ExtensionListing entry) {
    final version = '2.$code';
    final file = 'ireader-$language-${name.toLowerCase()}-v$version';
    return !entry.adult &&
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
  }) : super(url, items, link, link, null);
  final String attribute;
  final int? maxPage;
  @override
  String request(String query, int page) {
    if (page < 1 || maxPage != null && page > maxPage!) {
      throw const SourceFailure('Outside the supported page range.');
    }
    return super.request(query, page);
  }
}

final class AttributeAuthor extends DetailRules {
  const AttributeAuthor(super.title, String author) : super(author: author);
}

final class AttributeChapters extends ChapterRules {
  const AttributeChapters(String items, {this.nestedTitle, this.unique = false})
    : super(items, 'self', 'self', false);
  final String? nestedTitle;
  final bool unique;
}
