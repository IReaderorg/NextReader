import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.novelonline.en': PortSite(
    '8534783734268209516',
    'NovelOnline',
    'en',
    2,
    'novelsonline.net',
  ),
  'ireader.novelsonline.en': PortSite(
    '3828938891924570401',
    'NovelsOnline',
    'en',
    1,
    'novelsonline.org',
  ),
};

final class _Cards extends CatalogRules {
  const _Cards(String path)
    : super(path, '.top-novel-block', 'h2', 'h2 a', null);
}

sealed class OnlineNovels extends ArchiveSource {
  OnlineNovels(
    super.entry,
    super.site, {
    required super.listings,
    required super.search,
    bool reverse = false,
  }) : super(
         details: const DetailRules('h1'),
         summary: null,
         listImage: '.top-novel-cover img',
         detailImage: '.novel-cover a > img',
         chapters: ChapterRules(
           'ul.chapter-chs > li > a',
           'self',
           'self',
           reverse,
         ),
         content: '#contentall',
       );

  static OnlineNovels? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return site.name == 'NovelsOnline'
        ? NovelsOnline._(entry, site)
        : _RatedArchive(entry, site);
  }

  @override
  Uri? bookLink(Uri? url) =>
      url != null && url.pathSegments.isNotEmpty && !url.hasQuery ? url : null;

  Element? _field(Document doc, String label) {
    for (final node in doc.querySelectorAll('.novel-detail-item')) {
      final heading = node.querySelector('h6')?.text.trim();
      if (heading == label || label == 'Author(s)' && heading == 'Author') {
        return node.querySelector('.novel-detail-body');
      }
    }
    return null;
  }

  @override
  String description(Document doc, String fallback) =>
      _field(doc, 'Description')?.text.trim() ?? fallback;

  @override
  String author(Document doc, String fallback) {
    final names = _field(doc, 'Author(s)')
        ?.querySelectorAll('li')
        .map((name) => name.text.trim())
        .where((value) => value.isNotEmpty)
        .join(', ');
    return names == null || names.isEmpty ? fallback : names;
  }
}

/// Only the .org edition accepts the reviewed POST title form.
final class NovelsOnline extends OnlineNovels {
  NovelsOnline._(super.entry, super.site)
    : super(
        listings: const {SourceOrder.popular: _Cards('/top-novel/{page}')},
        search: const _Cards('/detailed-search'),
      );
}

final class _RatedArchive extends OnlineNovels {
  _RatedArchive(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.rating: AttributeCatalog(
            '/top-novel/{page}?change_type=top_rated',
            '.top-novel-block',
            'h2 a',
            titleSelector: 'h2',
            attribute: null,
            maxPage: 100,
          ),
          SourceOrder.views: AttributeCatalog(
            '/top-novel/{page}?change_type=view',
            '.top-novel-block',
            'h2 a',
            titleSelector: 'h2',
            attribute: null,
            maxPage: 100,
          ),
        },
        // The published search path contains no substitution for a title.
        search: const CatalogRules(
          '/sResults.php',
          'li',
          'a',
          'a',
          null,
          localSearch: true,
        ),
        reverse: true,
      );

  @override
  Element? thumbnail(Element item) => item.localName == 'li'
      ? item.querySelector('img')
      : super.thumbnail(item);
}
