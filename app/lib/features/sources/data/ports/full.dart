import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.allnovelfull.en': PortSite(
    '3273374795580060030',
    'AllNovelFull',
    'en',
    4,
    'novgo.net',
  ),
  'ireader.novelfull.en': PortSite(
    '1811616907726599068',
    'NovelFull',
    'en',
    9,
    'novelfull.com',
  ),
};

/// These two publishers page both listings and chapter archives. AllNovelFull
/// supplies an explicit Next link. NovelFull supplies a zero-based last page.
final class FullSource extends OrderedSource {
  FullSource._(
    ExtensionListing entry,
    PortSite site, {
    required super.listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.chapters,
    required super.content,
    required this.listImage,
    required this.detailImage,
    required this.counted,
  }) : super(
         id: site.id,
         name: site.name,
         language: site.language,
         version: site.code,
         base: Uri.https(site.host, '/'),
         edition: entry,
         toc: null,
       );
  final String listImage, detailImage;
  final bool counted;

  static FullSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    if (site.name == 'NovelFull') {
      return FullSource._(
        entry,
        site,
        counted: true,
        listings: {
          SourceOrder.latest: _novel('/latest-release-novel?page={page}'),
          SourceOrder.popular: _novel('/most-popular?page={page}'),
        },
        search: _novel('/search?keyword={query}&page={page}'),
        listImage: '.col-xs-3 img',
        detailImage: '.book img',
        details: const DetailRules('.info-holder h3.title', author: '.info a'),
        summary: '.desc-text p',
        chapters: const AttributeChapters('ul.list-chapter li a'),
        content: 'div.txt h4,p',
      );
    }
    return FullSource._(
      entry,
      site,
      counted: false,
      listings: {
        SourceOrder.popular: _all('/most-popular'),
        SourceOrder.latest: _all('/latest-release-novel'),
      },
      search: _all('/search?keyword={query}'),
      listImage: 'div.pic img',
      detailImage: 'div.m-book1 div.pic img',
      details: const DetailRules('div.m-desc h1.tit', author: 'div.right a.a1'),
      summary: 'div.inner p',
      chapters: const AttributeChapters('div.m-newest2 ul.ul-list5 li a[href]'),
      content: '#chapter-content p',
    );
  }

  static CatalogRules _novel(String endpoint) =>
      AttributeCatalog(endpoint, 'div.archive div.row', 'h3.truyen-title a');
  static CatalogRules _all(String endpoint) => AttributeCatalog(
    '$endpoint${endpoint.contains('?') ? '&' : '?'}page={page}',
    'div.ul-list1 div.li-row',
    'div.txt h3 a[href]',
    first: endpoint,
  );

  int pageCount(Document doc) {
    final raw = doc.querySelector('li.last > a')?.attributes['data-page'];
    final last = int.tryParse(raw ?? '', radix: 10);
    if (last == null || last < 0 || last >= 32) {
      throw const SourceFailure('Invalid chapter page count.');
    }
    return last + 1;
  }

  Uri? nextPage(Document doc, Uri book, int page, int? count) {
    final next = book.replace(queryParameters: {'page': '${page + 1}'});
    if (counted) return page < (count ?? 0) ? next : null;
    final raw = doc
        .querySelector('a[data-page-action=next][href]')
        ?.attributes['href'];
    if (raw == null) return null;
    try {
      return sourceUrl(raw, base: book, origin: base) == next ? next : null;
    } on FormatException {
      return null;
    }
  }
}
