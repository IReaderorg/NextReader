import 'package:html/dom.dart';

import '../../domain/source.dart';

import 'site.dart';

// IReader-extensions repov2, 13c305b1. Use published IDs even where the
// implementation's internal ID or display capitalization differs.
const _sites = {
  'ireader.wuxiaworldsite.en': PortSite(
    '2450173456282426491',
    'WuxiaWorldSite',
    'en',
    11,
    'wuxiaworld.site',
  ),
  'ireader.arnovel.ar': PortSite(
    '3293873882157672578',
    'ArNovel',
    'ar',
    6,
    'ar-no.com',
  ),
  'ireader.translatinotaku.en': PortSite(
    '7147657071576330951',
    'TranslatinOtaku',
    'en',
    1,
    'translatinotaku.net',
  ),
  'ireader.armtl.ar': PortSite(
    '2849828800266938903',
    'Armtl',
    'ar',
    2,
    'ar-mtl.club',
  ),
  'ireader.bonnovel.en': PortSite(
    '2333798197559718091',
    'BonNovel',
    'en',
    1,
    'bonnovel.com',
  ),
  'ireader.boxnovel.en': PortSite(
    '7944537582591806060',
    'BoxNovel',
    'en',
    2,
    'boxnovel.com',
  ),
  'ireader.clicknovel.en': PortSite(
    '54364737947706668',
    'ClickNovel',
    'en',
    3,
    'clicknovel.net',
  ),
  'ireader.cratenovel.en': PortSite(
    '7189516452515805356',
    'CrateNovel',
    'en',
    3,
    'cratenovel.com',
  ),
  'ireader.fantasyworldonline.en': PortSite(
    '8647163629065721427',
    'FantasyWorldOnline',
    'en',
    1,
    'www.f-w-o.com',
  ),
  'ireader.fenrirtranslations.en': PortSite(
    '1327181612556208781',
    'FenrirTranslations',
    'en',
    1,
    'fenrirtranslations.com',
  ),
  'ireader.firstkissnovel.en': PortSite(
    '9156701735617666710',
    'FirstKissNovel',
    'en',
    2,
    '1stkissnovel.love',
  ),
  'ireader.foxaholic.multi': PortSite(
    '6724672701508730673',
    'Foxaholic',
    'multi',
    1,
    'foxaholic.com',
  ),
  'ireader.freefullnovel.en': PortSite(
    '527839248443933967',
    'FreeFullNovel',
    'en',
    1,
    'freefullnovel.com',
  ),
  'ireader.freenovel.en': PortSite(
    '2254821738872597124',
    'Freenovel',
    'en',
    2,
    'freenovel.me',
  ),
  'ireader.lightnovelheaven.en': PortSite(
    '325496543424009435',
    'LightNovelHeaven',
    'en',
    2,
    'lightnovelheaven.com',
    'series',
  ),
  'ireader.lnmtlfr.fr': PortSite(
    '1123819821847037987',
    'Lnmtlfr',
    'fr',
    1,
    'lnmtlfr.com',
  ),
  'ireader.lunarletters.en': PortSite(
    '456874262407358433',
    'LunarLetters',
    'en',
    2,
    'www.lunarletters.com',
    'series',
  ),
  'ireader.massnovel.fr': PortSite(
    '8287940850852350427',
    'MassNovel',
    'fr',
    1,
    'massnovel.fr',
  ),
  'ireader.meionovel.in': PortSite(
    '8515552738858372359',
    'MeioNovel',
    'in',
    3,
    'meionovel.id',
  ),
  'ireader.mixednovelnet.en': PortSite(
    '869193328628467512',
    'MixedNovelNet',
    'en',
    1,
    'mixednovel.net',
  ),
  'ireader.morenovel.in': PortSite(
    '1593827716174730771',
    'MoreNovel',
    'in',
    3,
    'morenovel.net',
  ),
  'ireader.mtlnovelclub.en': PortSite(
    '1237722447688444845',
    'MTLNovelClub',
    'en',
    3,
    'mtlnovel.club',
  ),
  'ireader.myboxnovel.en': PortSite(
    '5790249646776885579',
    'MyBoxNovel',
    'en',
    1,
    'myboxnovel.com',
  ),
  'ireader.mysticalseries.en': PortSite(
    '107236148391477817',
    'MysticalSeries',
    'en',
    3,
    'mysticalseries.com',
  ),
  'ireader.neosekaitranslations.en': PortSite(
    '3148538527760704097',
    'Neosekaitranslations',
    'en',
    2,
    'www.neosekaitranslations.com',
  ),
  'ireader.newnovelorg.en': PortSite(
    '6248476999710063148',
    'NewNovelOrg',
    'en',
    1,
    'newnovel.org',
  ),
  'ireader.novel4up.ar': PortSite(
    '2811323081963026244',
    'Novel4Up',
    'ar',
    3,
    'novel4up.com',
  ),
  'ireader.novelmultiverse.en': PortSite(
    '7362702157956218287',
    'NovelMultiverse',
    'en',
    2,
    'www.novelmultiverse.com',
  ),
  'ireader.noveltranslate.en': PortSite(
    '7757870478899123755',
    'NovelTranslate',
    'en',
    2,
    'noveltranslate.com',
  ),
  'ireader.onekissnovel.en': PortSite(
    '3356054362536333166',
    'OneKissNovel',
    'en',
    1,
    '1stkissnovel.org',
  ),
  'ireader.randomnovel.en': PortSite(
    '8863216505293688826',
    'RandomNovel',
    'en',
    1,
    'randomnovel.com',
  ),
  'ireader.readwebnovels.en': PortSite(
    '9174866830202346832',
    'ReadWebNovels',
    'en',
    3,
    'readwebnovels.net',
  ),
  'ireader.sleepytranslations.en': PortSite(
    '4241748576174736976',
    'SleepyTranslations',
    'en',
    2,
    'sleepytranslations.com',
    'series',
  ),
  'ireader.sonicmtl.en': PortSite(
    '6617238382094245814',
    'SonicMTL',
    'en',
    3,
    'www.sonicmtl.com',
  ),
  'ireader.turkcelightnovels.tu': PortSite(
    '6268824866070402479',
    'TurkceLightNovels',
    'tu',
    3,
    'turkcelightnovels.com',
    'light-novel',
  ),
  'ireader.usefulnovel.en': PortSite(
    '1660609925621122556',
    'UsefulNovel',
    'en',
    1,
    'usefulnovel.com',
  ),
  'ireader.webnovelover.en': PortSite(
    '1868935542606851810',
    'WebNovelLover',
    'en',
    3,
    'www.webnovelover.com',
  ),
  'ireader.zetrotranslation.en': PortSite(
    '2826105369931651814',
    'ZetroTranslation',
    'en',
    1,
    'zetrotranslation.com',
  ),
  'ireader.zinnovel.en': PortSite(
    '6099353536715341961',
    'Zinnovel',
    'en',
    2,
    'zinnovel.com',
    'manga',
  ),
};

final class _Archive extends CatalogRules {
  _Archive(this.archive, this.order)
    : super(
        '/$archive/page/{page}/?m_orderby=$order',
        '.page-item-detail',
        '.post-title',
        '.post-title a',
        null,
      );
  final String archive, order;

  @override
  String request(String query, int page) =>
      page == 1 ? '/$archive/?m_orderby=$order' : super.request(query, page);
}

final class MadaraSource extends OrderedSource {
  MadaraSource._(ExtensionListing entry, PortSite site)
    : super(
        id: site.id,
        name: site.name,
        language: site.language,
        version: site.code,
        base: Uri.https(site.host, '/'),
        edition: entry,
        // The upstream rating key is misspelled and New routes back to latest.
        // Keep only distinct, unambiguous publisher query keys.
        listings: site.name == 'WuxiaWorldSite'
            ? const {
                SourceOrder.latest: AttributeCatalog(
                  '/novels-list/page/{page}/',
                  'div.page-item-detail',
                  'h3.h5 a',
                  attribute: null,
                ),
                SourceOrder.popular: AttributeCatalog(
                  '/novels-list/page/{page}/?m_orderby=views',
                  'div.page-item-detail',
                  'h3.h5 a',
                  attribute: null,
                ),
              }
            : site.name == 'TranslatinOtaku'
            ? const {
                SourceOrder.latest: AttributeCatalog(
                  '/novel/page/{page}/',
                  '.page-item-detail, .c-tabs-item__content',
                  '.post-title a[href]',
                  attribute: null,
                  first: '/novel/',
                ),
              }
            : {
                SourceOrder.latest: _Archive(site.archive, 'latest'),
                SourceOrder.alphabetical: _Archive(site.archive, 'alphabet'),
                SourceOrder.trending: _Archive(site.archive, 'trending'),
                SourceOrder.views: _Archive(site.archive, 'views'),
              },
        search: _pagedSearch(site.name)
            ? const AttributeCatalog(
                '/page/{page}/?s={query}&post_type=wp-manga',
                'div.c-tabs-item__content, .page-item-detail',
                '.post-title a[href]',
                attribute: null,
                first: '/?s={query}&post_type=wp-manga',
              )
            : const CatalogRules(
                '/?s={query}&post_type=wp-manga&op=&author=&artist=&release=&adult=',
                'div.c-tabs-item__content',
                'div.post-title h3.h4 a',
                'div.post-title h3.h4 a',
                null,
              ),
        details: const DetailRules(
          'div.post-title > h1',
          author: 'div.author-content > a',
        ),
        summary: 'div.description-summary div.summary__content',
        toc: null,
        chapters: MadaraChapters(scoped: site.name == 'TranslatinOtaku'),
        content: site.name == 'WuxiaWorldSite'
            ? 'div.read-container .reading-content p'
            : site.name == 'TranslatinOtaku'
            ? '.reading-content > .text-left > p, .reading-content > p'
            : '.text-left p, .text-right p',
      );

  static MadaraSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? MadaraSource._(entry, site)
        : null;
  }

  static bool _pagedSearch(String name) =>
      name == 'ArNovel' || name == 'TranslatinOtaku';
  bool get bookFallback => name == 'WuxiaWorldSite';
  bool get pathForm => _pagedSearch(name) || bookFallback;
  bool get hasAlternate => !pathForm || bookFallback;
  bool get scoped => name == 'TranslatinOtaku';

  Uri formEndpoint(String path, {bool alternate = false}) {
    final parsed = Uri.tryParse(path);
    if (!pathForm ||
        alternate && !bookFallback ||
        parsed == null ||
        parsed.hasScheme ||
        parsed.hasAuthority ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        !path.startsWith('/') ||
        parsed.path != path ||
        path.contains('..') ||
        path.contains(r'\')) {
      throw const SourceFailure('Invalid book path.');
    }
    final parts = parsed.pathSegments;
    final allowed = scoped || bookFallback
        ? const {'novel'}
        : const {'novel', 'series', 'book', 'رواية'};
    if (parts.length != 3 ||
        !allowed.contains(parts.first) ||
        parts.last.isNotEmpty ||
        !RegExp(
          r'^[\p{L}\p{M}\p{N}_-]{1,220}$',
          unicode: true,
        ).hasMatch(parts[1])) {
      throw const SourceFailure('Invalid novel path.');
    }
    return sourceUrl(
      alternate ? path : '${path}ajax/chapters/',
      base: base,
      origin: base,
    );
  }

  String? chapterId(Document doc, Uri book) {
    if (pathForm) {
      final path = book.path.endsWith('/') ? book.path : '${book.path}/';
      formEndpoint(path);
      return path;
    }
    final id = doc
        .querySelector('.rating-post-id')
        ?.attributes['value']
        ?.trim();
    return id != null && validBookId(id) ? id : null;
  }

  String author(Document doc, String fallback) {
    final value = doc
        .querySelector('div.author-content > a')
        ?.attributes['title']
        ?.trim();
    return value == null || value.isEmpty ? fallback : value;
  }

  String chapterText(Document doc, String body) {
    if (scoped || body.isEmpty) return body;
    if (bookFallback) {
      final headings = doc
          .querySelectorAll('div.read-container .reading-content h3')
          .map((node) => node.text.trim())
          .where((s) => s.isNotEmpty);
      return [...headings, body].join('\n\n');
    }
    final text = body
        .split('\n\n')
        .map((line) => line.replaceAll('Read latest Chapters at', '').trim())
        .where((line) => line.isNotEmpty)
        .join('\n\n');
    if (text.isEmpty) return '';
    var heading = doc.querySelector('.text-center')?.text.trim() ?? '';
    if (heading.isEmpty) {
      heading = doc.querySelector('#chapter-heading')?.text.trim() ?? '';
    }
    return heading.isEmpty ? text : '$heading\n\n$text';
  }

  Map<String, String> get headers => {
    'User-Agent': bookFallback
        ? 'Mozilla/5.0 (Linux; Android 12; Pixel 6 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/94.0.4606.85 Mobile Safari/537.36 OPR/66.2.3445.62346'
        : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/104.0.0.0 Safari/537.36',
    'Cache-Control': 'max-age=0',
    'Referer': base.origin,
  };
}

final class MadaraChapters extends ChapterRules {
  const MadaraChapters({required this.scoped})
    : super('li.wp-manga-chapter', 'a', 'a', !scoped);
  final bool scoped;
  bool locked(Element row) =>
      row.classes.contains('locked') ||
      row.classes.contains('premium') ||
      row.querySelector('.fa-lock') != null;
}
