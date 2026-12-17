import '../../domain/source.dart';
import 'site.dart';
import 'json.dart';

const _link = "div.txt a[href*='/novel/']";

final class _Section extends AttributeCatalog {
  const _Section(this.path)
    : super('/sort/$path/{page}', 'div.ul-list1 div.li-row', _link);
  final String path;
  @override
  String request(String query, int page) =>
      page <= 1 ? '/sort/$path' : super.request(query, page);
}

/// This native edition shares a published ID with a separate JS edition.
/// The exact native filenames and format must still match.
final class FreeWebNovel extends OrderedSource {
  static const _site = PortSite(
    '3970612267773145070',
    'FreeWebNovel',
    'en',
    21,
    'freewebnovel.com',
  );

  FreeWebNovel._(ExtensionListing entry)
    : super(
        id: entry.id,
        name: entry.name,
        language: entry.language,
        version: _site.code,
        base: Uri.https(_site.host, '/'),
        edition: entry,
        listings: const {
          SourceOrder.latest: _Section('latest-release'),
          SourceOrder.popular: _Section('most-popular'),
          SourceOrder.newest: _Section('latest-novel'),
        },
        search: const AttributeCatalog(
          '/search?keyword={query}&page={page}',
          'div.ul-list1 div.li-row',
          _link,
        ),
        details: const AttributeAuthor('div.m-desc h1.tit', 'div.right a.a1'),
        summary: 'div.inner p',
        toc: null,
        chapters: const AttributeChapters('li a[href]', unique: true),
        content: 'div.txt #article h4, div.txt #article p',
      );

  static FreeWebNovel? reviewed(ExtensionListing entry) =>
      entry.packageName == 'ireader.freewebnovel.en' && _site.matches(entry)
      ? FreeWebNovel._(entry)
      : null;

  Uri pageUrl(Uri book, int page) {
    if (book.hasQuery || !book.path.startsWith('/novel/')) {
      throw const SourceFailure('Invalid FreeWebNovel book address.');
    }
    return book.replace(
      queryParameters: {'ajax': 'chapters', 'page': '$page', 'pageSize': '200'},
    );
  }

  ({String html, int total}) pageData(String raw) {
    final value = portJson(raw);
    if (value case {'html': final String fragment}) {
      final count = value['totalPage'] ?? 1;
      final total = count is int
          ? count
          : count is String
          ? int.tryParse(count, radix: 10)
          : null;
      if (total != null &&
          total >= 1 &&
          total <= 32 &&
          fragment.trim().isNotEmpty) {
        return (html: '<ul>$fragment</ul>', total: total);
      }
    }
    throw const SourceFailure('Invalid FreeWebNovel chapter page.');
  }
}
