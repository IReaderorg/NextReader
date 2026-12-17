import 'package:html/dom.dart';

import '../../domain/source.dart';

/// Only constants pinned against the publisher snapshot can construct this recipe.
final class _Site {
  const _Site(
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
    return entry.id == id &&
        entry.name == name &&
        entry.language == language &&
        entry.code == code &&
        entry.version == version &&
        entry.files.length == 2 &&
        entry.files.first.toString() == 'apk/$file.apk' &&
        entry.files.last.toString() == 'jar/$file.jar';
  }
}

// IReader-extensions repov2, 13c305b1. Use published IDs even where the
// implementation's internal ID or display capitalization differs.
const _sites = {
  'ireader.armtl.ar': _Site(
    '2849828800266938903',
    'Armtl',
    'ar',
    2,
    'ar-mtl.club',
  ),
  'ireader.bonnovel.en': _Site(
    '2333798197559718091',
    'BonNovel',
    'en',
    1,
    'bonnovel.com',
  ),
  'ireader.boxnovel.en': _Site(
    '7944537582591806060',
    'BoxNovel',
    'en',
    2,
    'boxnovel.com',
  ),
  'ireader.clicknovel.en': _Site(
    '54364737947706668',
    'ClickNovel',
    'en',
    3,
    'clicknovel.net',
  ),
  'ireader.cratenovel.en': _Site(
    '7189516452515805356',
    'CrateNovel',
    'en',
    3,
    'cratenovel.com',
  ),
  'ireader.fantasyworldonline.en': _Site(
    '8647163629065721427',
    'FantasyWorldOnline',
    'en',
    1,
    'www.f-w-o.com',
  ),
  'ireader.fenrirtranslations.en': _Site(
    '1327181612556208781',
    'FenrirTranslations',
    'en',
    1,
    'fenrirtranslations.com',
  ),
  'ireader.firstkissnovel.en': _Site(
    '9156701735617666710',
    'FirstKissNovel',
    'en',
    2,
    '1stkissnovel.love',
  ),
  'ireader.foxaholic.multi': _Site(
    '6724672701508730673',
    'Foxaholic',
    'multi',
    1,
    'foxaholic.com',
  ),
  'ireader.freefullnovel.en': _Site(
    '527839248443933967',
    'FreeFullNovel',
    'en',
    1,
    'freefullnovel.com',
  ),
  'ireader.freenovel.en': _Site(
    '2254821738872597124',
    'Freenovel',
    'en',
    2,
    'freenovel.me',
  ),
  'ireader.lightnovelheaven.en': _Site(
    '325496543424009435',
    'LightNovelHeaven',
    'en',
    2,
    'lightnovelheaven.com',
    'series',
  ),
  'ireader.lnmtlfr.fr': _Site(
    '1123819821847037987',
    'Lnmtlfr',
    'fr',
    1,
    'lnmtlfr.com',
  ),
  'ireader.lunarletters.en': _Site(
    '456874262407358433',
    'LunarLetters',
    'en',
    2,
    'www.lunarletters.com',
    'series',
  ),
  'ireader.massnovel.fr': _Site(
    '8287940850852350427',
    'MassNovel',
    'fr',
    1,
    'massnovel.fr',
  ),
  'ireader.meionovel.in': _Site(
    '8515552738858372359',
    'MeioNovel',
    'in',
    3,
    'meionovel.id',
  ),
  'ireader.mixednovelnet.en': _Site(
    '869193328628467512',
    'MixedNovelNet',
    'en',
    1,
    'mixednovel.net',
  ),
  'ireader.morenovel.in': _Site(
    '1593827716174730771',
    'MoreNovel',
    'in',
    3,
    'morenovel.net',
  ),
  'ireader.mtlnovelclub.en': _Site(
    '1237722447688444845',
    'MTLNovelClub',
    'en',
    3,
    'mtlnovel.club',
  ),
  'ireader.myboxnovel.en': _Site(
    '5790249646776885579',
    'MyBoxNovel',
    'en',
    1,
    'myboxnovel.com',
  ),
  'ireader.mysticalseries.en': _Site(
    '107236148391477817',
    'MysticalSeries',
    'en',
    3,
    'mysticalseries.com',
  ),
  'ireader.neosekaitranslations.en': _Site(
    '3148538527760704097',
    'Neosekaitranslations',
    'en',
    2,
    'www.neosekaitranslations.com',
  ),
  'ireader.newnovelorg.en': _Site(
    '6248476999710063148',
    'NewNovelOrg',
    'en',
    1,
    'newnovel.org',
  ),
  'ireader.novel4up.ar': _Site(
    '2811323081963026244',
    'Novel4Up',
    'ar',
    3,
    'novel4up.com',
  ),
  'ireader.novelmultiverse.en': _Site(
    '7362702157956218287',
    'NovelMultiverse',
    'en',
    2,
    'www.novelmultiverse.com',
  ),
  'ireader.noveltranslate.en': _Site(
    '7757870478899123755',
    'NovelTranslate',
    'en',
    2,
    'noveltranslate.com',
  ),
  'ireader.onekissnovel.en': _Site(
    '3356054362536333166',
    'OneKissNovel',
    'en',
    1,
    '1stkissnovel.org',
  ),
  'ireader.randomnovel.en': _Site(
    '8863216505293688826',
    'RandomNovel',
    'en',
    1,
    'randomnovel.com',
  ),
  'ireader.readwebnovels.en': _Site(
    '9174866830202346832',
    'ReadWebNovels',
    'en',
    3,
    'readwebnovels.net',
  ),
  'ireader.sleepytranslations.en': _Site(
    '4241748576174736976',
    'SleepyTranslations',
    'en',
    2,
    'sleepytranslations.com',
    'series',
  ),
  'ireader.sonicmtl.en': _Site(
    '6617238382094245814',
    'SonicMTL',
    'en',
    3,
    'www.sonicmtl.com',
  ),
  'ireader.turkcelightnovels.tu': _Site(
    '6268824866070402479',
    'TurkceLightNovels',
    'tu',
    3,
    'turkcelightnovels.com',
    'light-novel',
  ),
  'ireader.usefulnovel.en': _Site(
    '1660609925621122556',
    'UsefulNovel',
    'en',
    1,
    'usefulnovel.com',
  ),
  'ireader.webnovelover.en': _Site(
    '1868935542606851810',
    'WebNovelLover',
    'en',
    3,
    'www.webnovelover.com',
  ),
  'ireader.zetrotranslation.en': _Site(
    '2826105369931651814',
    'ZetroTranslation',
    'en',
    1,
    'zetrotranslation.com',
  ),
  'ireader.zinnovel.en': _Site(
    '6099353536715341961',
    'Zinnovel',
    'en',
    2,
    'zinnovel.com',
    'manga',
  ),
};

final class _Archive extends CatalogRules {
  _Archive(this.archive)
    : super(
        '/$archive/page/{page}/?m_orderby=latest',
        '.page-item-detail',
        '.post-title',
        '.post-title a',
        null,
      );
  final String archive;

  @override
  String request(String query, int page) =>
      page == 1 ? '/$archive/?m_orderby=latest' : super.request(query, page);
}

final class MadaraSource extends Source {
  MadaraSource._(ExtensionListing entry, _Site site)
    : super(
        id: site.id,
        name: site.name,
        language: site.language,
        version: site.code,
        base: Uri.https(site.host, '/'),
        edition: entry,
        browse: _Archive(site.archive),
        search: const CatalogRules(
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
        chapters: const ChapterRules('li.wp-manga-chapter', 'a', 'a', true),
        content: '.text-left p, .text-right p',
      );

  static MadaraSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null &&
            site.matches(entry) &&
            !entry.adult &&
            entry.format == ExtensionFormat.ireader
        ? MadaraSource._(entry, site)
        : null;
  }

  static bool validId(String value) =>
      RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(value);

  String? chapterId(Document doc) {
    final id = doc
        .querySelector('.rating-post-id')
        ?.attributes['value']
        ?.trim();
    return id != null && validId(id) ? id : null;
  }

  String author(Document doc, String fallback) {
    final value = doc
        .querySelector('div.author-content > a')
        ?.attributes['title']
        ?.trim();
    return value == null || value.isEmpty ? fallback : value;
  }

  String chapterText(Document doc, String body) {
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
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/104.0.0.0 Safari/537.36',
    'Cache-Control': 'max-age=0',
    'Referer': base.origin,
  };
}
