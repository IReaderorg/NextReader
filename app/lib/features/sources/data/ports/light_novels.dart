part of 'structured.dart';

final class _Shelf extends CatalogRules {
  const _Shelf(String list)
    : super(
        '/api/novel/$list?index={page}&limit=20',
        'results',
        'novel_name',
        'novel_slug',
        null,
      );
  @override
  String request(String query, int page) {
    if (page < 1) {
      throw const SourceFailure('Invalid page.');
    }
    return super.request(query, (page - 1) * 20);
  }
}

final class _LightNovels extends StructuredSource {
  _LightNovels(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _Shelf('latest-release-novel'),
          SourceOrder.popular: _Shelf('hot-novel'),
          SourceOrder.completed: _Shelf('completed-novels'),
        },
        search: const _Listing(
          '/api/search?keyword={query}&index=0&limit=200',
          'results',
        ),
        chapters: const ChapterRules('results', 'chapter_name', 'slug', false),
        content: 'cachedChapterInfo',
      );

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(portJson(raw)['results']);

  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['novel_slug']);
    if (!slug.startsWith('/') || !_slug(slug.substring(1))) return null;
    return (
      url: base.resolve('/novel$slug'),
      title: _string(row['novel_name']),
      author: '',
    );
  }

  @override
  Uri? cover(PortRow row) => publicLink(_string(row['novel_image']));

  @override
  Uri detailsUrl(Uri url) {
    final parts = url.pathSegments;
    if (url.hasQuery ||
        parts.length != 2 ||
        parts.first != 'novel' ||
        !_slug(parts.last)) {
      throw _invalid;
    }
    return url;
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final props = _nextProps(html.parse(raw)) ?? (throw _invalid);
    final info = _map(props['novelInfo']);
    final card = verified(info, bookUrl);
    final id = info['novel_id'].toString();
    if (!validBookId(id)) {
      throw _invalid;
    }
    final authors = _rows(props['authors'] ?? []);
    final author = authors.isEmpty ? '' : _string(authors.first['name']);
    return (
      book: (title: card.title, author: author, url: bookUrl),
      summary: _string(info['novel_description']),
      cover: cover(info),
      chapters: const [],
      pages: [base.resolve('/api/chapters?id=$id&index=0&limit=5000')],
    );
  }

  @override
  List<RemoteChapter> additional(String raw, Uri book, Uri page) {
    final data = portJson(raw);
    final rows = data['results'];
    if (rows is! List ||
        rows.length > 5000 ||
        data['total'] != rows.length ||
        data['start'] != 0) {
      throw _invalid;
    }
    final entries = <Uri, RemoteChapter>{};
    for (final value in rows) {
      final row = _map(value);
      if (unavailableRow(row)) continue;
      final path = _string(row['slug']);
      final key = publicLink(path);
      final title = _string(row['chapter_name']);
      if (key == null ||
          key.path != path ||
          !isChapter(key) ||
          title.isEmpty ||
          entries.containsKey(key)) {
        throw _invalid;
      }
      entries[key] = (url: key, title: title);
    }
    return entries.values.toList();
  }

  @override
  bool isChapter(Uri url) {
    final parts = url.pathSegments;
    return !url.hasQuery &&
        parts.length >= 2 &&
        parts.length <= 6 &&
        (parts.first == 'chapter' ||
            parts.first == 'novel' && parts.length > 2) &&
        parts.every(_slug);
  }

  @override
  String read(String raw, ParseMarkup markup) {
    final data = _nextProps(html.parse(raw)) ?? (throw _invalid);
    final chapter = _map(data['cachedChapterInfo']);
    if (unavailableRow(chapter)) {
      throw _invalid;
    }
    final heading = _string(chapter['chapter_name']);
    final body = _string(chapter['content']).replaceAll(
      r'\u003c/p\u003e\u003cp\u003e\u003c/p\u003e\u003cp\u003e',
      '</p><p>',
    );
    final text = markup(html.parse(body), 'body');
    if (text.isEmpty) {
      throw _invalid;
    }
    return heading.isEmpty ? text : '$heading\n\n$text';
  }
}
