import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.novelbin.en': PortSite(
    '1876355330276701201',
    'NovelBin',
    'en',
    4,
    'novelbin.com',
  ),
  'ireader.readnovelfull.en': PortSite(
    '2528364313208007455',
    'ReadNovelFull',
    'en',
    4,
    'readnovelfull.com',
  ),
  'ireader.tsundoku.pt': PortSite(
    '4543668598314739675',
    'Tsundoku',
    'pt',
    1,
    'tsundoku.com.br',
  ),
  'ireader.tunovelaligera.es': PortSite(
    '948400227371517555',
    'TuNovelaLigera',
    'es',
    1,
    'tunovelaligera.com',
  ),
};

/// Only the publisher's exact flagged editions enter this lookup. The
/// application checks the reader's opt-in before making them available.
sealed class OptInSource extends OrderedSource {
  OptInSource(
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
    this.heading,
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
  final String? heading;
  static OptInSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry, adult: true)) return null;
    return switch (site.name) {
      'NovelBin' => _Numbered(entry, site, full: false),
      'ReadNovelFull' => _Numbered(entry, site, full: true),
      'Tsundoku' => _Tsundoku(entry, site),
      'TuNovelaLigera' => _TuNovela(entry, site),
      _ => null,
    };
  }

  bool accepts(Uri book);
  String author(Document doc, String fallback) => fallback;
  ChapterSlice? first(Document doc, Uri book) => null;
  ChapterSlice following(Document doc, Uri book, int page) =>
      throw const SourceFailure('Unexpected chapter page.');
  Uri? _url(Element node, Uri book) {
    final link = node.attributes['href']?.trim();
    if (link == null || link.isEmpty || link.startsWith('#')) return null;
    try {
      return sourceUrl(link, base: book, origin: base);
    } on FormatException {
      return null;
    }
  }
}

/// Both English indexes publish numbered chapter links, sometimes via a
/// separate archive. Only links belonging to this exact book are retained.
final class _Numbered extends OptInSource {
  _Numbered(super.entry, super.site, {required this.full})
    : super(
        listings: full
            ? {
                for (final order in const {
                  SourceOrder.latest: 'latest-release-novel',
                  SourceOrder.trending: 'hot-novel',
                  SourceOrder.completed: 'completed-novel',
                  SourceOrder.popular: 'most-popular-novel',
                }.entries)
                  order.key: _list(
                    '/novel-list/${order.value}?page={page}',
                    full,
                  ),
              }
            : {
                for (final order in const {
                  SourceOrder.latest: '',
                  SourceOrder.popular: '&sort=popular',
                  SourceOrder.rating: '&sort=rating',
                  SourceOrder.alphabetical: '&sort=name',
                }.entries)
                  order.key: _list(
                    '/sort/latest?page={page}${order.value}',
                    full,
                  ),
              },
        search: _list(
          '${full ? "/novel-list" : ""}/search?keyword={query}&page={page}',
          full,
        ),
        details: DetailRules(
          'h3.title',
          author: full ? null : '.novel-info .author a',
        ),
        summary: full
            ? '.desc-text'
            : '.novel-description-block, #novel-description-content',
        listImage: full ? 'img.cover, img' : 'img.cover',
        detailImage: full ? '.book img' : 'meta[property="og:image"]',
        chapters: ChapterRules(
          full
              ? 'ul.list-chapter li a[href]'
              : '#list-chapter a[href], .chapter-item a[href]',
          '.nchr-text',
          'self',
          false,
        ),
        content: '#chr-content p, .chr-c p, .chapter-content p',
      );
  final bool full;

  static CatalogRules _list(String path, bool full) {
    final link = full ? '.novel-title a' : 'h3.novel-title a';
    return CatalogRules(
      path,
      full ? '.novel-title' : '.row',
      full ? 'a' : link,
      full ? 'a' : link,
      null,
    );
  }

  @override
  bool accepts(Uri book) =>
      !book.hasQuery &&
      (full ? RegExp(r'^/[a-z0-9-]+\.html$') : RegExp(r'^/b/[a-zA-Z0-9_-]+$'))
          .hasMatch(book.path);
  @override
  String author(Document doc, String fallback) => full
      ? doc
                .querySelector('[itemprop=author] meta[itemprop=name]')
                ?.attributes['content']
                ?.trim() ??
            fallback
      : fallback;
  @override
  ChapterSlice first(Document doc, Uri book) {
    if (full) {
      final id = doc
          .querySelector('[data-novel-id]')
          ?.attributes['data-novel-id'];
      if (id != null && validBookId(id)) {
        return (
          chapters: const [],
          next: base.resolve('/ajax/chapter-archive?novelId=$id'),
          total: null,
        );
      }
    }
    return following(doc, book, 0);
  }

  @override
  ChapterSlice following(Document doc, Uri book, int page) {
    final root = full
        ? book.path.substring(0, book.path.length - 5)
        : book.path;
    final pattern = RegExp(r'^/chapter-([0-9]{1,9})-[^/]*$');
    final items = <Uri, ({int number, RemoteChapter item})>{};
    for (final link in doc.querySelectorAll(chapters.items)) {
      final url = _url(link, book);
      if (url == null || !url.path.startsWith('$root/')) {
        continue;
      }
      final match = pattern.firstMatch(url.path.substring(root.length));
      if (match == null) {
        continue;
      }
      final n = int.parse(match.group(1)!);
      final label = (link.querySelector(chapters.title)?.text ?? link.text)
          .trim();
      items.putIfAbsent(
        url,
        () => (
          number: n,
          item: (url: url, title: label.isEmpty ? 'Chapter $n' : label),
        ),
      );
    }
    final sorted = items.values.toList()
      ..sort((a, b) => a.number.compareTo(b.number));
    return (
      chapters: sorted.map((c) => c.item).toList(),
      next: null,
      total: null,
    );
  }
}

final class _Tsundoku extends OptInSource {
  _Tsundoku(super.entry, super.site)
    : super(
        listings: {
          for (final sort in const {
            SourceOrder.latest: 'latest',
            SourceOrder.alphabetical: 'title',
            SourceOrder.popular: 'popular',
          }.entries)
            sort.key: _list('order=${sort.value}'),
        },
        search: _list('title={query}'),
        details: const DetailRules('h1.entry-title'),
        summary: '.entry-content.entry-content-single div',
        listImage: 'img',
        detailImage: '.main-info .thumb img',
        chapters: const ChapterRules(
          '#chapterlist ul > li',
          '.chapternum',
          'a',
          false,
        ),
        heading: '.headpost .entry-title',
        content: '#readerarea',
      );
  static CatalogRules _list(String query) => CatalogRules(
    '/manga/?type=novel&$query&page={page}',
    '.listupd .bsx',
    '.tt',
    'a',
    null,
  );

  @override
  bool accepts(Uri book) => book.path != '/' && book.path != '/manga/';
  @override
  String author(Document doc, String fallback) {
    for (final row in doc.querySelectorAll('.tsinfo .imptdt')) {
      final text = row.text.trim();
      if (text.startsWith('Autor')) {
        return text.replaceFirst(RegExp(r'^Autor\s*:?\s*'), '');
      }
    }
    return fallback;
  }
}

final class _TuNovela extends OptInSource {
  _TuNovela(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/novelas/page/{page}/',
            '.page-item-detail, .c-tabs-item__content',
            '.post-title a[href]',
            attribute: null,
            first: '/novelas/',
          ),
        },
        search: const AttributeCatalog(
          '/page/{page}/?s={query}&post_type=wp-manga',
          'div.c-tabs-item__content, .page-item-detail',
          '.post-title a[href]',
          attribute: null,
          first: '/?s={query}&post_type=wp-manga',
        ),
        details: const DetailRules(
          'div.post-title > h1',
          author: 'div.author-content > a',
        ),
        summary: '.description-summary .summary__content',
        listImage: 'img',
        detailImage: 'div.summary_image a img',
        chapters: const ChapterRules(
          'ul[id^=lcp_instance_] > li > a[href]',
          'self',
          'self',
          false,
        ),
        content: '.entry-content_wrap > p, .reading-content > .text-left > p',
      );
  @override
  bool accepts(Uri book) =>
      !book.hasQuery && RegExp(r'^/novelas/[^/]+/?$').hasMatch(book.path);
  Uri _page(Uri book, int n) => book.replace(
    path: book.path.endsWith('/') ? book.path : '${book.path}/',
    query: 'lcp_page0=$n',
  );

  @override
  ChapterSlice first(Document doc, Uri book) {
    for (final other in doc.querySelectorAll(
      '.wp-biographia-container-around, .code-block, ul[id^=lcp_], a[href*=capitulo-]',
    )) {
      other.remove();
    }
    return (chapters: const [], next: _page(book, 1), total: null);
  }

  @override
  ChapterSlice following(Document doc, Uri book, int page) {
    final entries = <Uri, RemoteChapter>{};
    final root = _page(book, page).path;
    for (final link in doc.querySelectorAll(chapters.items)) {
      final url = _url(link, book);
      final name = link.text.trim();
      if (url == null ||
          url.path.startsWith(root) ||
          url.path == book.path ||
          name.isEmpty) {
        continue;
      }
      entries[url] = (url: url, title: name);
    }
    final cursor = doc.querySelector('a.lcp_nextlink[href]');
    final next = cursor == null ? null : _page(book, page + 1);
    if (cursor != null &&
        _url(cursor, _page(book, page))?.queryParameters['lcp_page0'] !=
            '${page + 1}') {
      throw const SourceFailure('Unexpected chapter page.');
    }
    return (chapters: entries.values.toList(), next: next, total: null);
  }
}
