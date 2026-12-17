import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'json.dart';
import 'site.dart';

const _sites = {
  'ireader.kaystranslations.en': PortSite(
    '6907172317408571137',
    'KaysTranslations',
    'en',
    1,
    'kaystls.site',
  ),
};

const _invalid = SourceFailure(
  'The public Kay listing or chapter list has changed.',
);
const _paragraphs = '.entry-content .wp-block-column > p.wp-block-paragraph';
const _endpoint = '/wp-admin/admin-ajax.php';

/// A prepared form exists for one public list request only. Its endpoint and
/// sort key cannot be supplied by a repository or taken from the page.
final class _Grid extends AttributeCatalog {
  const _Grid(this.sort, [this.nonce])
    : super(
        nonce == null ? '/browse/' : _endpoint,
        'article.kay-card',
        '.kay-card-title a[href]',
        attribute: null,
      );
  final String sort;
  final String? nonce;
  @override
  bool get paginated => true;
}

final class KaysTranslations extends ArchiveSource {
  KaysTranslations._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: _Grid('popular'),
          SourceOrder.latest: _Grid('updated_free'),
        },
        search: const CatalogRules(_endpoint, 'results', 'title', 'url', null),
        details: const DetailRules('.entry-content .wp-block-column > h1'),
        summary: _paragraphs,
        listImage: '.kay-card-thumb img',
        detailImage: '.entry-content .wp-block-cover img',
        chapters: const ChapterRules('chapters', 'title', 'href', false),
        content: _paragraphs,
      );

  static KaysTranslations? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? KaysTranslations._(entry, site)
        : null;
  }

  @override
  Uri? bookLink(Uri? url) => url == null || url.path == '/' ? null : url;

  bool needsForm(CatalogRules listing, int page) =>
      listing != browse || page != 1;

  CatalogRules prepare(Document doc, CatalogRules listing) {
    final nonce = doc
        .querySelector('#kay-browse-grid[data-nonce]')
        ?.attributes['data-nonce'];
    if (listing is! _Grid ||
        !listings.values.contains(listing) ||
        nonce == null ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(nonce)) {
      throw _invalid;
    }
    return _Grid(listing.sort, nonce);
  }

  Map<String, String> form(CatalogRules listing, int page) {
    if (listing is! _Grid ||
        listing.nonce == null ||
        page < 1 ||
        page > 10000) {
      throw _invalid;
    }
    return {
      'action': 'kay_browse_query',
      '_wpnonce': listing.nonce!,
      'status': 'all',
      'sort': listing.sort,
      'page': '$page',
    };
  }

  String grid(String response) {
    final data = portJson(response);
    final cards = data['html'];
    if (cards is! String || data['pagination'] is! String) {
      throw _invalid;
    }
    return cards;
  }

  Uri? _link(Object? path) {
    if (path is! String || path.trim().isEmpty || path.startsWith('#')) {
      return null;
    }
    try {
      return sourceUrl(path, base: base, origin: base);
    } on FormatException {
      return null;
    }
  }

  (List<RemoteBook>, Map<Uri, Uri>) searchResults(String raw) {
    final books = <Uri, RemoteBook>{}, covers = <Uri, Uri>{};
    for (final row in portArray(
      raw,
    ).take(250).whereType<Map<String, dynamic>>()) {
      final url = bookLink(_link(row['url']));
      final title = row['title'];
      if (url == null || title is! String || title.trim().isEmpty) continue;
      books[url] = (title: title.trim(), url: url, author: '');
      if (_link(row['image']) case final cover?) {
        covers[url] = cover;
      }
    }
    return (books.values.toList(), covers);
  }

  @override
  ChapterSlice first(Document doc, Uri book) {
    for (final paragraph in doc.querySelectorAll(_paragraphs)) {
      if (paragraph.querySelector('a[href*="novelupdates.com"]') != null) {
        paragraph.remove();
      }
    }
    final js =
        doc.querySelector('script#kay-series-toc-js-js-after')?.text ?? '';
    final assignment = RegExp(r'window\.KaySeriesTOCData\s*=\s*')
        .firstMatch(js);
    if (assignment == null) {
      throw _invalid;
    }
    final data = portJson(
      js
          .substring(assignment.end)
          .split('\n')
          .first
          .trim()
          .replaceFirst(RegExp(r';$'), ''),
    );
    final locked = data['numLocked'], rows = data['chapters'];
    if (locked is! int ||
        locked < 0 ||
        rows is! List ||
        locked > rows.length ||
        rows.length > 10000) {
      throw _invalid;
    }

    final ordered = <({int ts, int id, Map<String, dynamic> row})>[];
    for (final row in rows) {
      if (row is! Map<String, dynamic>) {
        throw _invalid;
      }
      final ts = int.tryParse(row['ts'].toString()),
          id = int.tryParse(row['id'].toString());
      if (ts == null || id == null || ts < 0 || id <= 0) {
        throw _invalid;
      }
      ordered.add((ts: ts, id: id, row: row));
    }
    ordered.sort(
      (a, b) => a.ts == b.ts ? a.id.compareTo(b.id) : a.ts.compareTo(b.ts),
    );
    final chapters = <Uri, RemoteChapter>{};
    final volume = RegExp(r'/v(\d+)c\d+', caseSensitive: false);
    for (final item in ordered.take(ordered.length - locked)) {
      final row = item.row;
      final url = _link(row['href']);
      final title = row['title'];
      if (url == null ||
          title is! String ||
          chapters.containsKey(url) ||
          row['locked'] == true) {
        continue;
      }
      var label = title.replaceAll('&nbsp;', ' ').trim();
      if (label.isEmpty) {
        label = 'Chapter ${chapters.length + 1}';
      }
      final part = volume.firstMatch(url.path)?.group(1);
      if (part != null && !label.toLowerCase().startsWith('volume ')) {
        label = 'Volume $part $label';
      }
      chapters[url] = (title: label, url: url);
    }
    return (chapters: chapters.values.toList(), next: null, total: null);
  }
}
