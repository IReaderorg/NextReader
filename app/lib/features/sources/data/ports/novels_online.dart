import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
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

final class NovelsOnline extends ArchiveSource {
  NovelsOnline._(super.entry, super.site)
    : super(
        listings: const {SourceOrder.popular: _Cards('/top-novel/{page}')},
        search: const _Cards('/detailed-search'),
        details: const DetailRules('h1'),
        summary: null,
        listImage: '.top-novel-cover img',
        detailImage: '.novel-cover a > img',
        chapters: const ChapterRules(
          'ul.chapter-chs > li > a',
          'self',
          'self',
          false,
        ),
        content: '#contentall',
      );

  static NovelsOnline? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? NovelsOnline._(entry, site)
        : null;
  }

  @override
  Uri? bookLink(Uri? url) =>
      url != null && url.pathSegments.isNotEmpty && !url.hasQuery ? url : null;

  Element? _field(Document doc, String label) {
    for (final node in doc.querySelectorAll('.novel-detail-item')) {
      if (node.querySelector('h6')?.text.trim() == label) {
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
