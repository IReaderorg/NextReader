part of 'structured.dart';

final class _TimeListing extends _Listing {
  const _TimeListing(String route) : super(route, 'data');
  @override
  bool get paginated => true;
}

final class _NovelTime extends StructuredSource {
  _NovelTime(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _TimeListing(
            '/api/v1/novels?limit=30&sort=latest',
          ),
          SourceOrder.popular: _TimeListing(
            '/api/v1/novels?limit=30&sort=popular',
          ),
          SourceOrder.rating: _TimeListing(
            '/api/v1/novels?limit=30&sort=rating',
          ),
        },
        search: const _TimeListing('/api/v1/search?q={query}&limit=30'),
        chapters: const ChapterRules('data', 'title', 'slug', false),
        content: '.chapter-body p, article p, main p',
      );

  @override
  bool get usesCursors => true;

  String? _cursor(Object? metadata) {
    if (metadata == null) return null;
    final meta = _map(metadata);
    final more = meta['hasMore'] ?? false;
    if (more == false) return null;
    final value = meta['nextCursor'];
    if (more != true ||
        value is! String ||
        value.isEmpty ||
        value.length > 512 ||
        RegExp(r'[\u0000-\u0020\u007f]').hasMatch(value)) {
      throw _invalid;
    }
    return value;
  }

  (Iterable<PortRow>, String?) _page(String raw, bool search) {
    final root = portJson(raw);
    final data = search ? _map(root['data']) : root;
    final entries = data[search ? 'items' : 'data'];
    if (entries is! List || entries.length > 30) throw _invalid;
    return (_rows(entries), _cursor(search ? data : root['meta']));
  }

  @override
  Iterable<PortRow> rows(String raw, bool search) => _page(raw, search).$1;

  @override
  (PortCards, String?) listing(
    String raw,
    String query,
    CatalogRules rules,
    int page,
    String? index,
  ) {
    final (rows, next) = _page(raw, query.isNotEmpty);
    return (cards(rows, query), next);
  }

  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']), id = _string(row['id']);
    if (!_unicodeSlug(slug) || id.isNotEmpty && !_slug(id)) return null;
    final url = base.replace(
      pathSegments: ['ar', 'novel', slug],
      queryParameters: id.isEmpty ? null : {'novelId': id},
    );
    return (
      url: url,
      title: _fallback(row['title'], slug),
      author: _string(row['author']),
    );
  }

  @override
  Uri? cover(PortRow row) =>
      publicLink(_fallback(row['coverURL'], _string(row['coverUrl'])));

  bool _shape(Uri url, {required bool chapter}) {
    final p = url.pathSegments;
    final key = chapter ? 'chapterId' : 'novelId';
    final id = url.queryParameters[key];
    return p.length == (chapter ? 5 : 3) &&
        p.first == 'ar' &&
        p[1] == 'novel' &&
        _unicodeSlug(p[2]) &&
        (!chapter || p[3] == 'chapter' && _unicodeSlug(p[4])) &&
        (!url.hasQuery || id != null && _slug(id) && url.query == '$key=$id');
  }

  @override
  Uri detailsUrl(Uri url) {
    if (!_shape(url, chapter: false)) throw _invalid;
    return base.replace(
      pathSegments: ['api', 'v1', 'novels', url.pathSegments[2]],
    );
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final data = _map(portJson(raw)['data']);
    final expected = bookUrl.queryParameters['novelId'];
    final id = _fallback(data['id'], expected ?? '');
    if (!_slug(id) || expected != null && id != expected) throw _invalid;
    data['id'] = expected;
    data.putIfAbsent('slug', () => bookUrl.pathSegments.last);
    return (
      book: verified(data, bookUrl),
      summary: _fallback(
        data['descriptionLong'],
        _string(data['descriptionShort']),
      ),
      cover: cover(data),
      chapters: const [],
      pages: [
        base.resolve(
          '/api/v1/novels/$id/chapters/published?limit=200&sort=asc',
        ),
      ],
    );
  }

  @override
  ChapterSlice nextChapters(String raw, Uri book, Uri page) {
    final root = portJson(raw);
    final entries = root['data'];
    if (entries is! List || entries.length > 200) throw _invalid;
    final next = _cursor(root['meta']);
    final chapters = <Uri, RemoteChapter>{};
    for (final value in entries) {
      final row = _map(value);
      if (unavailableRow(row)) continue;
      final slug = _string(row['slug']), id = _string(row['id']);
      if (!_unicodeSlug(slug) || id.isNotEmpty && !_slug(id)) throw _invalid;
      final url = base.replace(
        pathSegments: [...book.pathSegments, 'chapter', slug],
        queryParameters: id.isEmpty ? null : {'chapterId': id},
      );
      if (chapters.containsKey(url)) throw _invalid;
      final order = int.tryParse(row['order'].toString());
      chapters[url] = (
        url: url,
        title: _fallback(
          row['title'],
          order != null && order >= 0 ? 'الفصل $order' : slug,
        ),
      );
    }
    return (
      chapters: chapters.values.toList(),
      next: next == null
          ? null
          : page.replace(
              queryParameters: {...page.queryParameters, 'cursor': next},
            ),
      total: null,
    );
  }

  @override
  bool isChapter(Uri url) => _shape(url, chapter: true);

  @override
  Uri chapterUrl(Uri url) {
    final id = url.queryParameters['chapterId'];
    return id == null ? url : base.resolve('/api/v1/chapters/$id');
  }

  @override
  String read(String raw, ParseMarkup markup) {
    if (raw.trimLeft().startsWith('<')) {
      final doc = html.parse(raw);
      for (final selector in ['.chapter-body p', 'article p', 'main p']) {
        if (doc.querySelector(selector) != null) return markup(doc, selector);
      }
      throw _invalid;
    }
    throw _invalid;
  }

  @override
  String readAt(Uri url, String raw, ParseMarkup markup) {
    final id = url.queryParameters['chapterId'];
    if (id == null) return read(raw, markup);
    final data = _map(portJson(raw)['data']);
    if (unavailableRow(data) || data['id'] != null && data['id'] != id) {
      throw _invalid;
    }
    final paragraphs = data['contentJson'];
    if (paragraphs is List) {
      final text = _rows(paragraphs)
          .map((p) => _string(p['text']))
          .where((s) => s.isNotEmpty)
          .join('\n\n');
      if (text.isNotEmpty) return text;
    }
    return _string(data['content'])
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join('\n\n');
  }
}
