part of 'structured.dart';

final class _Wuxia extends StructuredSource {
  _Wuxia(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: _Listing(
            '/browse?order_by=popular&page={page}',
            'listing',
          ),
          SourceOrder.latest: _Listing(
            '/browse?order_by=latest&page={page}',
            'listing',
          ),
          SourceOrder.rating: _Listing(
            '/browse?order_by=rating&page={page}',
            'listing',
          ),
        },
        search: const _Listing('/search/{query}?page={page}', 'result'),
        chapters: const ChapterRules('items', 'title', 'number', false),
        content: 'paragraphs',
      );
  PortRow props(String raw) {
    final text = html.parse(raw).querySelector('script#__NEXT_DATA__')?.text;
    if (text == null) {
      throw _invalid;
    }
    return _map(_map(portJson(text)['props'])['pageProps']);
  }

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(_map(props(raw)[search ? 'result' : 'listing'])['items']);
  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    if (!_slug(slug)) return null;
    return (
      title: _string(row['title']),
      url: base.resolve('/novel/$slug'),
      author: _fallback(
        _nested(row['author'], 'name'),
        _string(row['authorName']),
      ),
    );
  }

  @override
  Uri? cover(PortRow row) => image(_string(row['coverOriginal']));
  @override
  Uri detailsUrl(Uri url) {
    if (url.hasQuery ||
        !RegExp(r'^/novel/[a-zA-Z0-9_-]{1,256}$').hasMatch(url.path)) {
      throw _invalid;
    }
    return url;
  }

  int page(PortRow toc) {
    final n = int.tryParse(toc['page'].toString());
    if (n == null || n < 1 || n > 32) {
      throw _invalid;
    }
    return n;
  }

  List<RemoteChapter> listed(PortRow toc, Uri url) {
    final slug = url.pathSegments.last;
    final result = <Uri, RemoteChapter>{};
    for (final row in _rows(toc['items'])) {
      final n = int.tryParse(row['number'].toString());
      if (n == null || n < 0 || n > 2147483647 || _blocked(row)) continue;
      final uri = base.resolve('/chapter/$slug-$n');
      result.putIfAbsent(
        uri,
        () => (url: uri, title: _fallback(row['title'], 'Chapter $n')),
      );
    }
    return result.values.toList();
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final data = props(raw);
    final row = _map(data['novel']);
    final toc = _map(data['toc']);
    final current = toc['range'] == null ? 1 : page(_map(toc['range']));
    final numbers = _rows(toc['ranges'] ?? []).map(page).toSet()
      ..remove(current);
    final more = [
      for (final n in numbers.toList()..sort())
        bookUrl.replace(query: 'page=$n'),
    ];
    return (
      book: verified(row, bookUrl),
      summary: _string(row['description']),
      cover: cover(row),
      chapters: listed(toc, bookUrl),
      pages: more,
    );
  }

  @override
  List<RemoteChapter> additional(String raw, Uri book, Uri pageUrl) {
    final data = props(raw);
    verified(_map(data['novel']), book);
    final toc = _map(data['toc']);
    if (page(_map(toc['range'])).toString() !=
        pageUrl.queryParameters['page']) {
      throw _invalid;
    }
    return listed(toc, book);
  }

  @override
  void sort(List<RemoteChapter> chapters) {
    int number(RemoteChapter c) => int.parse(c.url.path.split('-').last);
    chapters.sort((a, b) => number(a).compareTo(number(b)));
  }

  @override
  bool isChapter(Uri url) =>
      !url.hasQuery &&
      RegExp(r'^/chapter/[a-zA-Z0-9_-]{1,256}-[0-9]{1,10}$').hasMatch(url.path);
  @override
  String read(String raw, ParseMarkup markup) {
    final chapter = _map(_map(props(raw)['data'])['chapter']);
    final lines = chapter['paragraphs'];
    if (_blocked(chapter) || lines is! List) {
      throw _invalid;
    }
    return lines
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join('\n\n');
  }
}
