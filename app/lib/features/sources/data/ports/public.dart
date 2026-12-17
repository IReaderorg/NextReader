import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.indowebnovel.in': PortSite(
    '971142529064073327',
    'IndoWebNovel',
    'in',
    2,
    'indowebnovel.id',
  ),
  'ireader.chireads.fr': PortSite(
    '1419695535768666529',
    'Chireads',
    'fr',
    2,
    'chireads.com',
  ),
  'ireader.coolnovel.en': PortSite(
    '6155709955353490564',
    'CoolNovel',
    'en',
    2,
    'www.novelcool.com',
  ),
  'ireader.pawread.en': PortSite(
    '8494608835809223663',
    'Pawread',
    'en',
    2,
    'm.pawread.com',
  ),
  'ireader.noveltop1net.en': PortSite(
    '1838324541872303334',
    'NovelTop1Net',
    'en',
    3,
    'novelbin.com',
  ),
  'ireader.scribblehub.en': PortSite(
    '1532879115917586894',
    'ScribbleHub',
    'en',
    4,
    'www.scribblehub.com',
  ),
  'ireader.royalroad.en': PortSite(
    '7901266723452589635',
    'RoyalRoad',
    'en',
    3,
    'www.royalroad.com',
  ),
  'ireader.webnovelsite.en': PortSite(
    '9209566972422369682',
    'WebNovelSite',
    'en',
    2,
    'webnovel.site',
  ),
};

/// Public text adapters backed by SourceFactory. The upstream
/// applyChapterSorting reverses a list when reverseChapterList is false.
final class PublicSource extends OrderedSource {
  PublicSource._(
    ExtensionListing entry,
    PortSite site, {
    required super.listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.chapters,
    required super.content,
    required this.detailImage,
    this.listImage = 'img',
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

  static PublicSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return switch (site.name) {
      'IndoWebNovel' => PublicSource._(
        entry,
        site,
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/page/{page}/',
            '.flexbox3 .flexbox3-item',
            'a',
            maxPage: 10,
          ),
        },
        search: const AttributeCatalog(
          '/page/{page}/?s={query}',
          '.flexbox2 .flexbox2-item',
          'a',
          maxPage: 10,
        ),
        details: const DetailRules('.series-title h2'),
        detailImage: '.series-thumb img',
        summary: '.series-synops p',
        chapters: const AttributeChapters('.series-chapter li .flexch-infoz a'),
        heading: '.title-chapter',
        content: '.readersss p',
      ),
      'Chireads' => PublicSource._(
        entry,
        site,
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/category/translatedtales/page/{page}/',
            '#content li',
            '.news-list-tit h5 a',
            attribute: null,
            maxPage: 50,
          ),
        },
        search: const AttributeCatalog(
          '/search?x=0&y=0&name={query}',
          '#content li',
          '.news-list-tit h5 a',
        ),
        details: const DetailRules('.inform-title'),
        detailImage: '.inform-product img',
        summary: '.inform-inform-txt',
        chapters: const ChapterRules(
          '.chapitre-table a',
          'self',
          'self',
          false,
        ),
        heading: '.article-title',
        content: '#content p',
      ),
      'CoolNovel' => PublicSource._(
        entry,
        site,
        listings: {
          SourceOrder.latest: _cool('/latest.html'),
          SourceOrder.popular: _cool('/popular.html'),
          SourceOrder.newest: _cool('/new_list.html'),
        },
        search: _cool('/search/?wd={query}'),
        details: const DetailRules('bookinfo-title, .bookinfo-title'),
        detailImage: '.bookinfo-pic img',
        listImage: '.book-pic a img',
        summary: '.bk-summary-txt',
        chapters: const AttributeChapters('.chp-item a', reverse: true),
        content: 'p',
      ),
      'Pawread' => PublicSource._(
        entry,
        site,
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/list_{page}/',
            '.list-comic',
            'a.txtA',
            attribute: null,
            maxPage: 20,
          ),
        },
        search: const CatalogRules(
          '/search/?keywords={query}',
          '.UpdateList .itemBox',
          'a.title',
          'a',
          null,
        ),
        details: const DetailRules('#comicName'),
        detailImage: '#Cover img',
        listImage: 'a img',
        summary: '#full-des',
        chapters: const PawLinks(),
        heading: '.chapter_name',
        content: '.content p',
      ),
      'NovelTop1Net' => PublicSource._(
        entry,
        site,
        listings: {SourceOrder.views: _top('/sort/top-view-novel?page={page}')},
        search: _top('/search?keyword={query}'),
        details: const MetaDetails(),
        detailImage: 'meta[itemprop="image"]',
        listImage: 'img.cover',
        summary: '.desc-text',
        chapters: const AttributeChapters('div.panel-body li > a'),
        content: '#chr-content p',
      ),
      'ScribbleHub' => PublicSource._(
        entry,
        site,
        listings: {
          SourceOrder.popular: _scribble(
            '/series-ranking/?sort=1&order=4&pg={page}',
          ),
          SourceOrder.latest: const AttributeCatalog(
            '/?pg={page}',
            'tr.toc_w',
            'a.fp_title',
          ),
        },
        search: _scribble('/?s={query}&post_type=fictionposts'),
        details: const DetailRules(
          'div.fic_title',
          author: 'span.auth_name_fic',
        ),
        detailImage: 'div.fic_image > img',
        summary: 'div.wi_fic_desc',
        chapters: const ChapterRules('ol.toc_ol li a', 'self', 'self', true),
        heading: 'div.chapter-title',
        content: 'div.chp_raw p',
      ),
      'RoyalRoad' => PublicSource._(
        entry,
        site,
        listings: {
          for (final route in _royalRoutes.entries)
            route.key: _royal('/fictions/${route.value}?page={page}'),
        },
        search: _royal('/fictions/search?page={page}&title={query}'),
        details: const DetailRules('h1.font-white', author: 'h4.font-white'),
        detailImage: '.thumbnail',
        summary: '.description p',
        chapters: const ChapterRules(
          '#chapters .chapter-row',
          'td:first-child a',
          'td:first-child a',
          false,
        ),
        content: '.chapter-content',
      ),
      'WebNovelSite' => PublicSource._(
        entry,
        site,
        listings: {
          SourceOrder.latest: _web(''),
          SourceOrder.trending: _web('trending'),
          SourceOrder.newest: _web('new-manga'),
          SourceOrder.views: _web('views'),
          SourceOrder.rating: _web('rating'),
        },
        search: const AttributeCatalog(
          '/page/{page}/?s={query}&post_type=wp-manga',
          '.c-tabs-item__content',
          'a',
        ),
        details: const DetailRules('.post-title h1'),
        detailImage: '.summary_image a img',
        summary: '.description-summary p',
        chapters: const ChapterRules(
          'li.wp-manga-chapter a',
          'self',
          'self',
          true,
        ),
        heading: '.cha-tit',
        content: 'div.reading-content h3,div.reading-content p',
      ),
      _ => null,
    };
  }

  static const _royalRoutes = {
    SourceOrder.latest: 'latest-updates',
    SourceOrder.trending: 'trending',
    SourceOrder.rating: 'best-rated',
    SourceOrder.popular: 'active-popular',
    SourceOrder.completed: 'complete',
    SourceOrder.weeklyPopular: 'weekly-popular',
    SourceOrder.newest: 'new-releases',
    SourceOrder.risingStars: 'rising-stars',
    SourceOrder.writathon: 'writathon',
  };

  static CatalogRules _royal(String endpoint) => AttributeCatalog(
    endpoint,
    '.fiction-list-item',
    '.fiction-title a',
    attribute: null,
    maxPage: 2000,
  );
  static CatalogRules _cool(String endpoint) => AttributeCatalog(
    endpoint,
    '.book-item',
    '.book-pic a',
    titleSelector: '.book-pic',
    maxPage: 1,
  );
  static CatalogRules _top(String endpoint) => AttributeCatalog(
    endpoint,
    'div[class="list list-novel col-xs-12"] > div[class="row"]',
    'h3.novel-title > a',
    maxPage: 100,
  );
  static CatalogRules _scribble(String endpoint) => CatalogRules(
    endpoint,
    'div.search_main_box',
    'div.search_title > a',
    'div.search_title > a',
    null,
  );
  static CatalogRules _web(String order) => AttributeCatalog(
    '/novel-list/page/{page}/${order.isEmpty ? '' : '?m_orderby=$order'}',
    '.page-content-listing .c-image-hover a',
    'self',
  );

  Uri? chapterArchive(Document doc) {
    if (name != 'NovelTop1Net') return null;
    final id =
        doc.querySelector('div[data-novel-id]')?.attributes['data-novel-id'] ??
        '';
    if (!validBookId(id)) throw const SourceFailure('Invalid book number.');
    return base.resolve('/ajax/chapter-archive?novelId=$id');
  }

  String? postToken(Uri book) {
    if (name == 'ScribbleHub') {
      final parts = book.pathSegments;
      if (parts.length >= 2 &&
          parts.first == 'series' &&
          validBookId(parts[1])) {
        return parts[1];
      }
      throw const SourceFailure('Invalid series address.');
    }
    if (name == 'WebNovelSite') {
      if (!book.hasQuery && _validPath.hasMatch(book.path)) return book.path;
      throw const SourceFailure('Invalid novel address.');
    }
    return null;
  }

  // An untrusted result cannot choose a handler or arbitrary request path.
  static final _validPath = RegExp(
    r'^/(?:novel|series|book)/[a-zA-Z0-9_-]{1,220}/$',
  );
  ({Uri url, Map<String, String> fields}) chapterRequest(String token) {
    if (name == 'ScribbleHub' && validBookId(token)) {
      return (
        url: base.resolve('/wp-admin/admin-ajax.php'),
        fields: {
          'action': 'wi_getreleases_pagination',
          'pagenum': '-1',
          'mypostid': token,
        },
      );
    }
    if (name == 'WebNovelSite' && _validPath.hasMatch(token)) {
      return (
        url: base.resolve('${token}ajax/chapters/'),
        fields: const <String, String>{},
      );
    }
    throw const SourceFailure('Invalid chapter request.');
  }
}

final class MetaDetails extends DetailRules {
  const MetaDetails()
    : super(
        'meta[property="og:novel:novel_name"]',
        author: 'meta[property="og:novel:author"]',
      );
}

final class PawLinks extends ChapterRules {
  const PawLinks()
    : super(
        '.filtr-item .item-box',
        'span:first-child',
        'span:nth-child(2)',
        false,
      );

  /// Read a literal root-relative argument. Never evaluate an event handler.
  Uri? linkFor(Element item, Uri base) {
    final code = item.querySelector(link)?.attributes['onclick'] ?? '';
    final path = RegExp(r"'(/[^'\s\\#]+)'").firstMatch(code)?.group(1);
    if (path == null || path.startsWith('//')) return null;
    try {
      return sourceUrl(path, base: base, origin: base);
    } on FormatException {
      return null;
    }
  }
}
