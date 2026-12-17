part of 'structured.dart';

const _seaListing = _Listing('/api/novels?limit=50&page={page}', 'novels');

final class _SeaNovel extends StructuredSource {
  _SeaNovel(super.entry, super.site)
    : super(
        listings: const {SourceOrder.latest: _seaListing},
        search: _seaListing,
        chapters: const ChapterRules('chapters', 'title', 'id', false),
        content: 'article.reader-content p',
      );

  @override
  Iterable<PortRow> rows(String raw, bool search) {
    final data = portArray(raw);
    if (data.length > 50) {
      throw _invalid;
    }
    return data.whereType<PortRow>();
  }

  @override
  bool matches(PortRow row, String query) {
    final term = query.trim().toLowerCase();
    return term.isEmpty ||
        _string(row['title_original']).toLowerCase().contains(term) ||
        _string(row['title_ar']).toLowerCase().contains(term);
  }

  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    if (!_slug(slug)) return null;
    return (
      url: base.resolve('/novels/$slug'),
      title: _fallback(row['title_ar'], _string(row['title_original'])),
      author: _string(row['author']),
    );
  }

  @override
  Uri? cover(PortRow row) {
    final slug = _string(row['slug']);
    final version = (row['cover_version'] ?? 1).toString();
    return _slug(slug) && _slug(version)
        ? base.resolve('/api/novel/$slug/cover?v=$version')
        : null;
  }

  @override
  Uri detailsUrl(Uri url) {
    final parts = url.pathSegments;
    if (url.hasQuery ||
        parts.length != 2 ||
        parts.first != 'novels' ||
        !_slug(parts.last)) {
      throw _invalid;
    }
    return base.resolve('/api/novel/${parts.last}');
  }

  Uri _page(Uri book, int offset) => base.resolve(
    '/api/novel/${book.pathSegments.last}/chapters?offset=$offset&limit=100',
  );

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final data = portJson(raw);
    data.putIfAbsent('slug', () => bookUrl.pathSegments.last);
    final card = verified(data, bookUrl);
    final titles = {_string(data['title_ar']), _string(data['title_original'])}
      ..remove('');
    return (
      book: (url: bookUrl, title: titles.join(' | '), author: card.author),
      summary: _string(data['description']),
      cover: cover(data),
      chapters: const [],
      pages: [_page(bookUrl, 0)],
    );
  }

  @override
  ChapterSlice nextChapters(String raw, Uri book, Uri page) {
    final data = portJson(raw);
    final offset = int.parse(page.queryParameters['offset']!);
    final rows = data['chapters'];
    final more = data['hasMore'] ?? false;
    if (rows is! List ||
        rows.length > 100 ||
        more is! bool ||
        more && rows.length != 100) {
      throw _invalid;
    }
    final chapters = <Uri, RemoteChapter>{};
    for (final value in rows) {
      final row = _map(value);
      if (unavailableRow(row)) continue;
      final id = row['id'].toString().replaceFirst(RegExp(r'\.0+$'), '');
      if (!validBookId(id)) {
        throw _invalid;
      }
      final url = base.resolve('${book.path}/chapters/$id');
      if (chapters.containsKey(url)) {
        throw _invalid;
      }
      chapters[url] = (url: url, title: _fallback(row['title'], 'Chapter $id'));
    }
    return (
      chapters: chapters.values.toList(),
      next: more ? _page(book, offset + 100) : null,
      total: null,
    );
  }

  @override
  bool isChapter(Uri url) {
    final parts = url.pathSegments;
    return !url.hasQuery &&
        parts.length == 4 &&
        parts.first == 'novels' &&
        _slug(parts[1]) &&
        parts[2] == 'chapters' &&
        validBookId(parts[3]);
  }

  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    for (final node in doc.querySelectorAll('.sr-only, .hidden')) {
      node.remove();
    }
    return markup(doc, '.reader-content p, .chapter-content p');
  }
}
