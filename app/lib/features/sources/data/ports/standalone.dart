import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

final class WbNovelSource extends OrderedSource {
  static const _site = PortSite(
    '6480076862656966258',
    'WbNovel',
    'in',
    2,
    'wbnovel.com',
  );
  WbNovelSource._(ExtensionListing entry)
    : super(
        id: entry.id,
        name: entry.name,
        language: entry.language,
        version: _site.code,
        base: Uri.https(_site.host, '/'),
        edition: entry,
        listings: {
          for (final choice in const {
            SourceOrder.latest: 'latest',
            SourceOrder.trending: 'trending',
            SourceOrder.newest: 'new-manga',
            SourceOrder.views: 'views',
            SourceOrder.rating: 'rating',
          }.entries)
            choice.key: AttributeCatalog(
              '/all-novel/page/{page}/?m_orderby=${choice.value}',
              '.page-item-detail .item-thumb',
              'a',
              maxPage: 50,
            ),
        },
        search: const CatalogRules(
          '/page/{page}/?s={query}&post_type=wp-manga',
          '.c-tabs-item .row',
          'a',
          'a',
          null,
        ),
        details: const DetailRules('.post-title', author: '.author-content a'),
        summary: 'summary__content p, .summary__content p',
        toc: null,
        chapters: const ChapterRules('.wp-manga-chapter', 'a', 'a', true),
        content: '.reading-content p',
      );
  static WbNovelSource? reviewed(ExtensionListing entry) =>
      entry.packageName == 'ireader.wbnovel.in' && _site.matches(entry)
      ? WbNovelSource._(entry)
      : null;
}

final class AllNovelSource extends Source {
  static const _site = PortSite(
    '4368737766418014452',
    'AllNovel',
    'en',
    1,
    'allnovel.org',
  );
  static const _rows = '.archive .row, .col-content .row, .list-novel .row';
  static const _link = 'h3.novel-title a, .novel-title a, h3 a';
  AllNovelSource._(ExtensionListing entry)
    : super(
        id: entry.id,
        name: entry.name,
        language: entry.language,
        version: _site.code,
        base: Uri.https(_site.host, '/'),
        edition: entry,
        browse: const AttributeCatalog(
          '/latest-release-novel?page={page}',
          _rows,
          _link,
          maxPage: 100,
        ),
        search: const AttributeCatalog('/search?keyword={query}', _rows, _link),
        details: const DetailRules(
          '.books .title, h3.title, .book-info .title',
          author:
              '.info span[title=Author], .info a[href*=author], span.author',
        ),
        summary: '.desc-text, .inner, .summary .content',
        toc: null,
        chapters: const AttributeChapters(
          '#list-chapter li a, .list-chapter li a, ul.chapter-list li a, #idData li a',
          nestedTitle: 'span, .chapter-text',
        ),
        content:
            '#chr-content p, #chapter-content p, .chapter-content p, .txt p',
      );
  static AllNovelSource? reviewed(ExtensionListing entry) =>
      entry.packageName == 'ireader.allnovel.en' && _site.matches(entry)
      ? AllNovelSource._(entry)
      : null;

  String? novelId(Document doc, Uri book) {
    final id =
        doc.querySelector('#rating')?.attributes['data-novel-id'] ??
        doc.querySelector('input#id_post')?.attributes['value'] ??
        RegExp(r'[0-9]+').firstMatch(book.path)?.group(0);
    return id != null && validBookId(id) ? id : null;
  }

  Uri archive(String id) => base.resolve('/ajax-chapter-option?novelId=$id');

  List<RemoteChapter> options(Document doc) {
    final items = <Uri, RemoteChapter>{};
    for (final node in doc.querySelectorAll('a, option')) {
      var label = node.attributes['title']?.trim() ?? '';
      if (label.isEmpty) label = node.text.trim();
      var link = node.attributes['href']?.trim() ?? '';
      if (link.isEmpty) link = node.attributes['value']?.trim() ?? '';
      if (label.isEmpty || link.isEmpty || link.startsWith('#')) continue;
      try {
        final url = sourceUrl(link, base: base, origin: base);
        items.putIfAbsent(url, () => (title: label, url: url));
      } on FormatException {
        continue;
      }
      if (items.length > 10000) {
        throw const SourceFailure('The chapter list exceeds 10,000 entries.');
      }
    }
    return items.values.toList();
  }
}
