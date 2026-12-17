import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'json.dart';
import 'site.dart';

const _sites = {
  'ireader.fenrirscans.tu': PortSite(
    '3038477531460102180',
    'FenrirScans',
    'tu',
    1,
    'fenrirscans.com',
  ),
  'ireader.novelokur.tu': PortSite(
    '7538357009551148185',
    'NovelOkur',
    'tu',
    1,
    'novelokur.com.tr',
  ),
};
const _invalid = SourceFailure(
  'The public source form changed or requires sign-in.',
);
const _changed = SourceFailure(
  'The source returned an unexpected archive page.',
);

/// A short-lived value from a public page. It belongs to one source and
/// operation. It is never stored in the installation, book or backup.
final class ArchiveForm {
  const ArchiveForm._(
    this.sourceId,
    this._nonce,
    this.page, {
    this.query = '',
    this.bookId,
  });
  final String sourceId, _nonce, query;
  final String? bookId;
  final int page;

  ArchiveForm? after(int total) => page >= total
      ? null
      : ArchiveForm._(sourceId, _nonce, page + 1, bookId: bookId);
}

typedef ArchivePost = Future<String> Function(
  TurkishSource source,
  ArchiveForm form,
);

final class _Series extends CatalogRules {
  _Series(this.fenrir, this.find)
    : super(
        fenrir || !find ? '/novel/' : '/novel/?search={query}',
        fenrir ? '.novel-card-dark' : 'a.novel-card-horizontal[href]',
        fenrir ? '.novel-card-title-dark a[href]' : '.title',
        fenrir ? '.novel-card-title-dark a[href]' : 'self',
        null,
      );
  final bool fenrir, find;

  @override
  bool get paginated => true;

  @override
  String request(String query, int page) {
    if (page < 1 ||
        page > 100 ||
        query.length > 512 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(query)) {
      throw const SourceFailure('Invalid public archive request.');
    }
    if (fenrir && !find && page > 1) return '/novel/page/$page/';
    return super.request(query, page);
  }
}

final class TurkishSource extends ArchiveSource {
  TurkishSource._(super.entry, super.site, this.fenrir)
    : super(
        listings: {SourceOrder.latest: _Series(fenrir, false)},
        search: _Series(fenrir, true),
        details: DetailRules(
          fenrir ? 'h1.novel-title-main' : 'h1.novel-title',
          author: fenrir
              ? '.novel-author .author-link'
              : '.novel-info .author-name',
        ),
        summary: fenrir ? '.description-full' : '#novelSynopsis',
        listImage: fenrir ? '.novel-card-cover-dark img' : '.cover img',
        detailImage: fenrir ? '.novel-cover-large img' : '.novel-cover img',
        chapters: ChapterRules(
          fenrir
              ? '.chapters-list a.chapter-title-link[href]'
              : '.chapter-list a.chapter-item[href]',
          fenrir ? 'self' : '.chapter-title',
          'self',
          false,
        ),
        content: fenrir ? '#htmlContent > p' : 'article#chapterContent > p',
      );
  final bool fenrir;
  static TurkishSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry, adult: true)) return null;
    return TurkishSource._(entry, site, site.name == 'FenrirScans');
  }

  @override
  Uri? bookLink(Uri? url) =>
      url != null &&
          url.origin == base.origin &&
          !url.hasQuery &&
          RegExp(r'^/novel/[^/]+/?$').hasMatch(url.path)
      ? url
      : null;

  @override
  String description(Document doc, String fallback) =>
      fenrir && fallback.isEmpty
      ? doc.querySelector('.description-short')?.text.trim() ?? ''
      : fallback;

  /// Match the publisher's fixed public form field without evaluating any
  /// page script. Refuse a challenge or a response with no matching field.
  String _nonce(String raw) {
    final pattern = fenrir
        ? RegExp(
            r'\bstarlab_ajax\s*=\s*\{[^}]{0,2048}?"nonce"\s*:\s*"([a-zA-Z0-9]{1,64})"',
          )
        : RegExp(
            r'''formData\.append\(\s*['"]nonce['"]\s*,\s*['"]([a-zA-Z0-9]{1,64})['"]''',
          );
    return pattern.firstMatch(raw)?.group(1) ?? (throw _invalid);
  }

  bool requiresForm(String query, int page) =>
      fenrir ? query.isNotEmpty : page > 1;
  ArchiveForm listingForm(String raw, String query, int page) =>
      ArchiveForm._(id, _nonce(raw), page, query: query);

  ArchiveForm? chapterForm(Document doc, String raw) {
    if (!fenrir) return null;
    final pager = doc.querySelector('.chapters-pagination-nav[data-novel-id]');
    if (pager == null) return null;
    final bookId = pager.attributes['data-novel-id'] ?? '';
    if (!validBookId(bookId)) {
      throw _invalid;
    }
    return ArchiveForm._(id, _nonce(raw), 1, bookId: bookId);
  }

  Map<String, String> fields(ArchiveForm request) {
    if (request.sourceId != id || request.page < 1) {
      throw _invalid;
    }
    final common = {'nonce': request._nonce, 'page': request.page.toString()};
    if (request.bookId case final book?) {
      if (!fenrir || request.page > 32 || !validBookId(book)) {
        throw _invalid;
      }
      return {...common, 'action': 'get_all_novel_chapters', 'novel_id': book};
    }
    final query = request.query;
    if (!requiresForm(query, request.page) ||
        query.length > 512 ||
        request.page > 100 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(query)) {
      throw _invalid;
    }
    return {
      ...common,
      'status': '',
      'genre': '',
      'search': query,
      if (fenrir) ...{
        'action': 'filter_novels_archive',
        'type': '',
        'sort': 'alphabetical',
        'order': 'asc',
      } else ...{
        'action': 'load_more_novels',
        'language': '',
        'orderby': 'name',
      },
    };
  }

  Map<String, dynamic> _data(String raw, int expected) {
    final result = portJson(raw);
    final data = result['data'];
    if (result['success'] != true ||
        data is! Map<String, dynamic> ||
        data['current_page'].toString() != '$expected') {
      throw _changed;
    }
    return data;
  }

  String results(String response, int page) {
    final data = _data(response, page);
    final last = int.tryParse(data['max_pages'].toString());
    final fragment = data['html'];
    if (last == null || last < page || fragment is! String) {
      throw _changed;
    }
    return fragment;
  }

  Uri? _chapter(Object? value) {
    if (value is! String ||
        !value.startsWith('${base.origin}/chapter/') ||
        value.contains('#')) {
      return null;
    }
    try {
      final url = sourceUrl(value, origin: base);
      if (!url.path.startsWith('/chapter/') ||
          url.path == '/chapter/' ||
          url.hasQuery) {
        return null;
      }
      return url;
    } on FormatException {
      return null;
    }
  }

  @override
  ChapterSlice first(Document doc, Uri book) {
    final found = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      if (a.classes.contains('locked') ||
          a.classes.contains('premium') ||
          a.querySelector('.fa-lock') != null) {
        continue;
      }
      final key = _chapter(a.attributes['href']);
      final text =
          (fenrir ? a.text : a.querySelector('.chapter-title')?.text ?? '')
              .trim();
      if (key != null && text.isNotEmpty) {
        found[key] = (title: text, url: key);
      }
    }
    return (chapters: found.values.toList(), next: null, total: null);
  }

  ({int total, List<RemoteChapter> entries}) chaptersPage(
    String raw,
    int expected,
  ) {
    final data = _data(raw, expected);
    final total = int.tryParse(data['total_pages'].toString());
    final rows = data['chapters'];
    if (rows is! List || total == null || total < expected || total > 32) {
      throw _changed;
    }
    final found = <Uri, RemoteChapter>{};
    for (final row in rows.whereType<Map<String, dynamic>>()) {
      if (const ['locked', 'is_locked', 'is_premium', 'paid'].any(
        (key) =>
            row[key] != null &&
            !const ['0', 'false'].contains(row[key].toString()),
      )) {
        continue;
      }
      final uri = _chapter(row['value']);
      final label = row['text'];
      if (uri != null && label is String && label.trim().isNotEmpty) {
        found[uri] = (title: label.trim(), url: uri);
      }
    }
    return (total: total, entries: found.values.toList());
  }
}
