import 'package:html/parser.dart' as html;

import '../../domain/source.dart';
import 'json.dart';
import 'site.dart';

const _sites = {
  'ireader.mtlnovelen.en': PortSite(
    '8534701682490653111',
    'MtlNovelEn',
    'en',
    2,
    'www.mtlnovel.com',
  ),
  'ireader.mtlnoveles.es': PortSite(
    '1239644387367325472',
    'MtlNovelEs',
    'es',
    2,
    'es.mtlnovel.com',
  ),
  'ireader.mtlnovelfr.fr': PortSite(
    '8224812544459805883',
    'MtlNovelFr',
    'fr',
    2,
    'fr.mtlnovel.com',
  ),
  'ireader.mtlnovelin.in': PortSite(
    '1158147437730880777',
    'MtlNovelIn',
    'in',
    2,
    'id.mtlnovel.com',
  ),
};

final class MtlSource extends OrderedSource {
  MtlSource._(ExtensionListing entry, PortSite site)
    : super(
        id: entry.id,
        name: entry.name,
        language: entry.language,
        version: site.code,
        base: Uri.https(site.host, '/'),
        edition: entry,
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/novel-list/?orderby=date&order=desc&status=all&pg={page}',
            'div.box',
            'a.list-title',
            attribute: 'aria-label',
          ),
          SourceOrder.popular: AttributeCatalog(
            '/monthly-rank/page/{page}/',
            'div.box',
            'a.list-title',
            attribute: 'aria-label',
          ),
        },
        search: const CatalogRules(
          '/wp-admin/admin-ajax.php?action=autosuggest&q={query}&__amp_source_origin=https%3A%2F%2Fwww.mtlnovels.com',
          'items',
          'title',
          'permalink',
          'cn',
        ),
        details: const DetailRules('h1.entry-title', author: '#author a'),
        summary: 'div.desc p',
        toc: null,
        chapters: const ChapterRules('div.ch-list p a', 'self', 'self', true),
        content: 'div.par p',
      );

  static MtlSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? MtlSource._(entry, site)
        : null;
  }

  Uri chapterList(Uri book) {
    if (book.hasQuery || !book.path.endsWith('/')) {
      throw const SourceFailure('Invalid MTL book address.');
    }
    return sourceUrl('chapter-list/', base: book, origin: base);
  }

  (List<RemoteBook>, Map<Uri, Uri>) searchResults(String raw) {
    final rows = portJson(raw)['items'];
    const invalid = SourceFailure('Invalid MTL search response.');
    if (rows is! List) throw invalid;
    final books = <Uri, RemoteBook>{};
    final covers = <Uri, Uri>{};
    if (rows.isEmpty) return (<RemoteBook>[], covers);
    if (rows.first case {'results': final List<dynamic> items}) {
      if (items.length > 250) throw invalid;
      for (final row in items) {
        if (row case {
          'title': final String label,
          'permalink': final String link,
        }) {
          if (label.length > 4096) throw invalid;
          final url = _url(link);
          if (url == null || books.containsKey(url)) continue;
          final title = html.parseFragment(label).text?.trim() ?? '';
          if (title.isEmpty) continue;
          final author = row['cn'];
          books[url] = (
            title: title,
            author: author is String ? author.trim() : '',
            url: url,
          );
          if (_url(row['thumbnail']) case final cover?) covers[url] = cover;
        }
      }
      return (books.values.toList(), covers);
    }
    throw invalid;
  }

  Uri? _url(Object? raw) {
    if (raw is! String || raw.trim().isEmpty || raw.contains('#')) return null;
    try {
      return sourceUrl(raw.trim(), base: base, origin: base);
    } on FormatException {
      return null;
    }
  }
}

Map<String, String> pixelHeaders(Uri base) => {
  'User-Agent': 'Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36',
  'Referer': base.origin,
  'Cache-Control': 'max-age=0',
};
