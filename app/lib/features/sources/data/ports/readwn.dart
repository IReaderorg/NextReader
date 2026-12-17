import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.fanmtl.en': PortSite(
    '8296136693518469991',
    'FanMTL',
    'en',
    3,
    'www.fanmtl.com',
  ),
  'ireader.ltnovel.en': PortSite(
    '9215118415900410639',
    'Ltnovel',
    'en',
    3,
    'www.ltnovel.com',
  ),
  'ireader.novelmt.en': PortSite(
    '8917153280498398435',
    'Novelmt',
    'en',
    3,
    'www.novelmt.com',
  ),
  'ireader.readwn.en': PortSite(
    '360679230228192343',
    'Readwn',
    'en',
    3,
    'www.readwn.com',
  ),
  'ireader.wuxiabox.en': PortSite(
    '476516676913011994',
    'Wuxiabox',
    'en',
    2,
    'www.wuxiabox.com',
  ),
  'ireader.wuxiafox.en': PortSite(
    '9058184096799034760',
    'Wuxiafox',
    'en',
    2,
    'www.wuxiafox.com',
  ),
  'ireader.wuxiaspot.en': PortSite(
    '2105100932086724288',
    'WuxiaSpot',
    'en',
    2,
    'www.wuxiaspot.com',
  ),
  'ireader.wuxiav.en': PortSite(
    '496739870442277884',
    'WuxiaV',
    'en',
    2,
    'www.wuxiav.com',
  ),
};

final class _Trending extends CatalogRules {
  const _Trending()
    : super(
        '/list/all/all-onclick-{page}.html',
        'li.novel-item',
        'h4',
        'a',
        null,
      );
  @override
  String request(String query, int page) {
    if (page < 1 || page > 998) {
      throw const SourceFailure('Outside the supported page range.');
    }
    return super.request(query, page);
  }
}

final class ReadWnSource extends Source {
  ReadWnSource._(ExtensionListing entry, PortSite site)
    : super(
        id: site.id,
        name: site.name,
        language: site.language,
        version: site.code,
        base: Uri.https(site.host, '/'),
        edition: entry,
        browse: const _Trending(),
        search: const CatalogRules(
          '/e/search/index.php',
          'li.novel-item',
          'h4',
          'a',
          null,
        ),
        details: const DetailRules(
          'h1.novel-title',
          author: 'span[itemprop=author]',
        ),
        summary: '.summary',
        toc: null,
        chapters: const ChapterRules(
          '.header-stats span > strong',
          'self',
          'self',
          false,
        ),
        content: '.chapter-content p',
      );

  static ReadWnSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? ReadWnSource._(entry, site)
        : null;
  }

  /// The upstream reader derives numbered URLs from a single count. Never
  /// accept page-supplied templates, query strings or unbounded counts.
  List<RemoteChapter> numbered(Document doc, Uri book) {
    final count =
        int.tryParse(
          doc.querySelector(chapters.items)?.text.trim() ?? '',
          radix: 10,
        ) ??
        0;
    if (count < 1 ||
        count > 10000 ||
        book.hasQuery ||
        !book.path.endsWith('.html')) {
      throw const SourceFailure('Invalid chapter count or book address.');
    }
    final prefix = book.toString().substring(0, book.toString().length - 5);
    return [
      for (var n = 1; n <= count; n++)
        (
          title: 'Chapter $n',
          url: sourceUrl('${prefix}_$n.html', origin: base),
        ),
    ];
  }

  Map<String, String> get searchHeaders => {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/92.0.4515.131 Safari/537.36',
    'Referer': '${base.origin}/search.html',
    'Origin': base.origin,
  };
}
