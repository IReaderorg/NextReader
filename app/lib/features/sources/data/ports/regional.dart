import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.jaomix.ru': PortSite(
    '6614572977670855607',
    'Jaomix',
    'ru',
    1,
    'jaomix.ru',
  ),
  'ireader.leafstudio.en': PortSite(
    '1363176977577976580',
    'LeafStudio',
    'en',
    1,
    'leafstudio.site',
  ),
  'ireader.novelhall.en': PortSite(
    '8288303759567562418',
    'NovelHall',
    'en',
    1,
    'novelhall.com',
  ),
  'ireader.rewayahfans.ar': PortSite(
    '3980836936578107254',
    'Rewayahfans',
    'ar',
    5,
    'rewayahfans.net',
  ),
  'ireader.rewayatfans.ar': PortSite(
    '3083109954792853783',
    'Rewayatfans',
    'ar',
    3,
    'rewayatfans.com',
  ),
};

final class RegionalSource extends OrderedSource {
  RegionalSource._(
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
  }) : super(
         id: site.id,
         name: site.name,
         language: site.language,
         version: site.code,
         base: Uri.https(site.host, '/'),
         edition: entry,
         toc: null,
       );
  final String detailImage, listImage;

  static RegionalSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return switch (site.name) {
      'LeafStudio' => RegionalSource._(
        entry,
        site,
        listings: {SourceOrder.popular: _leaf('')},
        search: _leaf('?search={query}&type=&language=&status=&sort='),
        details: const DetailRules('h1.title'),
        summary: 'div.desc_div > p',
        listImage: 'img.novel-item-Cover',
        detailImage: 'img#novel_cover',
        chapters: const ChapterRules('a.free_chap.chap', 'self', 'self', true),
        content: 'article > p.chapter_content',
      ),
      'NovelHall' => RegionalSource._(
        entry,
        site,
        listings: const {
          SourceOrder.popular: CatalogRules(
            '/all2022-{page}.html',
            'li.btm',
            'self',
            'a',
            null,
          ),
        },
        search: const CatalogRules(
          '/index.php?s=so&module=book&keyword={query}',
          'table tr',
          'td:nth-child(2)',
          'td:nth-child(2) a',
          null,
        ),
        details: const DetailRules('.book-info > h1'),
        summary: '.intro',
        listImage: '',
        detailImage: 'meta[property="og:image"]',
        chapters: const ChapterRules('#morelist ul > li', 'a', 'a', false),
        content: '#htmlContent',
      ),
      'Jaomix' => RegionalSource._(
        entry,
        site,
        listings: {
          for (final order in const {
            SourceOrder.weeklyPopular: 'topweek',
            SourceOrder.alphabetical: 'alphabet',
            SourceOrder.latest: 'upd',
            SourceOrder.newest: 'new',
            SourceOrder.views: 'count',
          }.entries)
            order.key: _jao('/?searchrn&sortby=${order.value}&gpage={page}'),
        },
        search: _jao(
          '/?searchrn={query}&but=Поиск по названию&sortby=upd&gpage={page}',
        ),
        details: const DetailRules('div.desc-book > h1'),
        summary: 'div#desc-tab',
        listImage: 'div.img-home > a > img',
        detailImage: 'div.img-book > img',
        chapters: const AttributeChapters('div.title a', reverse: true),
        content: 'div.entry-content',
      ),
      'Rewayatfans' => _fans(entry, site, media: false),
      'Rewayahfans' => _fans(entry, site, media: true),
      _ => null,
    };
  }

  static AttributeCatalog _jao(String path) =>
      AttributeCatalog(path, 'div.block-home > div.one', 'div.img-home > a');
  static CatalogRules _leaf(String query) => AttributeCatalog(
    '/novels/page/{page}$query',
    'a.novel-item',
    'self',
    attribute: null,
    titleSelector: 'p.novel-item-title',
    first: '/novels$query',
  );

  static RegionalSource _fans(
    ExtensionListing entry,
    PortSite site, {
    required bool media,
  }) {
    const completed = '/الروايات-المكتملة/';
    final listing = media
        ? 'figure.wp-block-image, figure.wp-block-media-text__media'
        : '.entry-content > figure.wp-block-image';
    final items = media ? 'figure.wp-block-image' : listing;
    final link = media ? '.wp-element-caption a' : 'figcaption a';
    return RegionalSource._(
      entry,
      site,
      listings: {
        SourceOrder.latest: AttributeCatalog(
          media ? '/' : '/page/{page}/',
          listing,
          'figcaption a',
          first: '/',
          attribute: null,
        ),
        SourceOrder.completed: CatalogRules(
          completed,
          items,
          'figcaption a',
          'figcaption a',
          null,
        ),
      },
      search: CatalogRules('/page/{page}/?s={query}', items, link, link, null),
      details: DetailRules(media ? 'figure.wp-block-image' : 'h1'),
      detailImage: media
          ? 'img'
          : '.entry-content > figure.wp-block-image img, .entry-content > img',
      summary: media ? 'div.entry-content > p' : null,
      chapters: ChapterRules(
        media ? '.has-medium-font-size a' : '.has-huge-font-size a',
        'self',
        'self',
        false,
      ),
      content: media
          ? '.entry-content .wp-block-spacer ~ p'
          : '.entry-content p',
    );
  }

  Uri? mediaLink(Element item) {
    if (name != 'Rewayahfans') return null;
    final path =
        item.querySelector('a[href]')?.attributes['href'] ??
        item.querySelector('img[data-permalink]')?.attributes['data-permalink'];
    if (path == null || path.isEmpty || path.startsWith('#')) return null;
    try {
      return sourceUrl(path, base: base, origin: base);
    } on FormatException {
      return null;
    }
  }

  String description(Document doc, String fallback) {
    if (name != 'Rewayahfans') return fallback;
    final entry = doc.querySelector('div.entry-content');
    if (entry == null) return '';
    var active = false;
    final lines = <String>[];
    for (final child in entry.children) {
      if (child.classes.contains('has-large-font-size')) {
        active = true;
        continue;
      }
      if (child.classes.contains('crowdsignal-vote-wrapper')) break;
      if (active && child.localName == 'p' && child.text.trim().isNotEmpty) {
        lines.add(child.text.trim());
      }
    }
    return lines.join('\n\n');
  }

  String author(Document doc, String fallback) {
    final field = switch (name) {
      'Jaomix' => ('#info-book > p', 'Автор:'),
      'NovelHall' => ('.total span', 'Author：'),
      _ => null,
    };
    if (field == null) return fallback;
    for (final item in doc.querySelectorAll(field.$1)) {
      final text = item.text.trim();
      if (text.startsWith(field.$2)) {
        return text.substring(field.$2.length).trim();
      }
    }
    return fallback;
  }
}
