part of 'structured.dart';

final class _Bright extends StructuredSource {
  _Bright(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _Listing('/series?page={page}', 'seriesList'),
        },
        search: const _Listing(
          '/series?page={page}&search={query}',
          'seriesList',
        ),
        chapters: const ChapterRules('chapters', 'name', 'slug', true),
        content: 'p,h1,h2,h3,li',
      );
  PortRow props(String raw) {
    final data = html
        .parse(raw)
        .querySelector('#app[data-page]')
        ?.attributes['data-page'];
    if (data == null) {
      throw _invalid;
    }
    return _map(portJson(data)['props']);
  }

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(_map(props(raw)['seriesList'])['data'])
          .where((r) => r['chapters_count'].toString() != '0');
  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    return _slug(slug)
        ? (
            title: _string(row['title']),
            url: base.resolve('/series/$slug'),
            author: '',
          )
        : null;
  }

  @override
  Uri? cover(PortRow row) => publicLink(_nested(row['cover'], 'url'));
  @override
  Uri detailsUrl(Uri url) {
    if (url.hasQuery ||
        !RegExp(r'^/series/[a-zA-Z0-9_-]{1,256}$').hasMatch(url.path)) {
      throw _invalid;
    }
    return url;
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final row = _map(props(raw)['series']);
    return (
      book: verified(row, bookUrl),
      summary: markup(html.parse(_string(row['description'])), 'body'),
      cover: cover(row),
      chapters: const [],
      pages: [bookUrl.replace(path: '${bookUrl.path}/chapters/free')],
    );
  }

  @override
  List<RemoteChapter> additional(String raw, Uri book, Uri page) {
    final result = <Uri, RemoteChapter>{};
    for (final row in _rows(portJson(raw)['chapters'])) {
      final slug = _string(row['slug']);
      if (!_slug(slug) || unavailableRow(row)) continue;
      final url = book.replace(path: '${book.path}/$slug');
      final title = _fallback(
        row['name'],
        _fallback(row['title'], 'Chapter $slug'),
      );
      result.putIfAbsent(url, () => (url: url, title: title));
    }
    return result.values.toList().reversed.toList();
  }

  @override
  bool isChapter(Uri url) =>
      !url.hasQuery &&
      RegExp(r'^/series/[a-zA-Z0-9_-]{1,256}/[a-zA-Z0-9_-]{1,256}$')
          .hasMatch(url.path);
  @override
  String read(String raw, ParseMarkup markup) {
    final page = props(raw);
    final row = _map(page['chapter']);
    if (page.containsKey('isUnlocked') &&
            !const ['true', '1'].contains(page['isUnlocked'].toString()) ||
        unavailableRow(row)) {
      throw _invalid;
    }
    final body = html.parse(_string(row['content']));
    final text = markup(body, content);
    return text.isEmpty ? markup(body, 'body') : text;
  }
}
