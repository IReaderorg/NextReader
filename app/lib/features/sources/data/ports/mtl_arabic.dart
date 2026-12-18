part of 'structured.dart';

final class _ArabicCatalog extends _Listing {
  const _ArabicCatalog(this.order)
    : super(order == null ? '/api/search?q={query}' : '/api/novels', 'novels');
  final SourceOrder? order;
  @override
  bool get paginated => true;
  @override
  String request(String query, int page) {
    if (page < 1 || page > 1000) {
      throw _invalid;
    }
    return super.request(
      query.trim().split(RegExp(r'[ \u00a0]+')).join('+'),
      page,
    );
  }
}

final class _MtlArabic extends StructuredSource {
  _MtlArabic(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: _ArabicCatalog(SourceOrder.popular),
          SourceOrder.completed: _ArabicCatalog(SourceOrder.completed),
          SourceOrder.latest: _ArabicCatalog(SourceOrder.latest),
        },
        search: const _ArabicCatalog(null),
        chapters: const ChapterRules('chapters', 'title', 'number', false),
        content: '#chapterText p, .chapter-text-content p, .chapter-paragraph',
      );

  @override
  bool apiMarker(Uri? target) =>
      target != null &&
      target.isAbsolute &&
      target.origin == base.origin &&
      RegExp(r'^/api/(?:search|novels(?:/[1-9][0-9]{0,18}/chapters)?)$')
          .hasMatch(target.path);
  @override
  Uri? indexFor(CatalogRules rules) =>
      rules == search ? base.resolve('/api/novels') : null;

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      portArray(raw).whereType<PortRow>();

  @override
  (PortCards, String?) listing(
    String raw,
    String query,
    CatalogRules rules,
    int page,
    String? index,
  ) {
    final byId = <String, PortRow>{};
    for (final row in rows(index ?? raw, false)) {
      final id = row['id'].toString();
      if (!validBookId(id) ||
          unavailableRow(row) ||
          book(row) == null ||
          _string(row['name']).isEmpty) {
        continue;
      }
      byId[id] = row;
    }
    final Iterable<PortRow> ordered;
    if (index != null) {
      final hits = {
        for (final row in rows(raw, true))
          if (!unavailableRow(row)) row['id'].toString(),
      };
      ordered = hits.map((id) => byId[id]).whereType<PortRow>();
    } else {
      final order = (rules as _ArabicCatalog).order;
      final novels = byId.values
          .where(
            (row) =>
                order != SourceOrder.completed || row['status'] == 'مكتملة',
          )
          .toList();
      int views(PortRow row) => int.tryParse(row['views'].toString()) ?? 0;
      novels.sort(
        (a, b) => order == SourceOrder.popular
            ? views(b).compareTo(views(a))
            : _string(b['lastUpdate']).compareTo(_string(a['lastUpdate'])),
      );
      ordered = novels;
    }
    return (cards(ordered.skip((page - 1) * 24).take(24), query), null);
  }

  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    if (!_unicodeSlug(slug)) {
      return null;
    }
    return (
      url: base.replace(pathSegments: [slug]),
      title: _string(row['name']),
      author: '',
    );
  }

  @override
  Uri? cover(PortRow row) {
    final file = _string(row['image']);
    if (file.length > 256 ||
        !RegExp(
          r'^[\p{L}\p{M}\p{N}_-][\p{L}\p{M}\p{N}_. -]*$',
          unicode: true,
        ).hasMatch(file)) {
      return null;
    }
    return base.replace(pathSegments: ['images', 'novels', file]);
  }

  @override
  Uri detailsUrl(Uri url) {
    if (url.hasQuery ||
        url.pathSegments.length != 1 ||
        !_unicodeSlug(url.pathSegments.first)) {
      throw _invalid;
    }
    return url;
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final doc = html.parse(raw);
    final data = portJson(doc.querySelector('script#__NOVEL__')?.text ?? '');
    final id = data['id'].toString();
    if (!validBookId(id)) {
      throw _invalid;
    }
    data.putIfAbsent('slug', () => bookUrl.pathSegments.first);
    data.putIfAbsent(
      'name',
      () => doc.querySelector('.novel-details-title')?.text,
    );
    return (
      book: verified(data, bookUrl),
      summary: _fallback(
        data['description'],
        _string(doc.querySelector('.novel-details-description')?.text),
      ),
      cover:
          cover(data) ??
          publicLink(
            doc.querySelector('.novel-details-image img')?.attributes['src'],
          ),
      chapters: const [],
      pages: [base.resolve('/api/novels/$id/chapters?page=1&limit=500')],
    );
  }

  @override
  ChapterSlice nextChapters(String raw, Uri book, Uri page) {
    final data = portJson(raw);
    final meta = _map(data['pagination']);
    final current = int.parse(page.queryParameters['page']!);
    final pages = int.tryParse(meta['totalPages'].toString());
    final total = int.tryParse(meta['totalChapters'].toString());
    if (pages == null ||
        pages < current ||
        pages > 32 ||
        total == null ||
        total < 1 ||
        total > 10000) {
      throw _invalid;
    }
    final chapters = <Uri, RemoteChapter>{};
    final entries = data['chapters'];
    if (entries is! List || entries.length > 500) {
      throw _invalid;
    }
    for (final value in entries) {
      final row = _map(value);
      if (unavailableRow(row)) {
        continue;
      }
      final number = row['number'].toString();
      if (!validBookId(number)) {
        throw _invalid;
      }
      final title = _string(row['title']);
      final url = book.replace(pathSegments: [book.pathSegments.first, number]);
      if (chapters.containsKey(url)) {
        throw _invalid;
      }
      chapters[url] = (
        url: url,
        title: title.isEmpty ? 'الفصل $number' : 'الفصل $number: $title',
      );
    }
    final next = current < pages
        ? page.replace(query: 'page=${current + 1}&limit=500')
        : null;
    return (chapters: chapters.values.toList(), next: next, total: total);
  }

  @override
  void sort(List<RemoteChapter> chapters) {
    int number(RemoteChapter item) => int.parse(item.url.pathSegments.last);
    chapters.sort((a, b) => number(a).compareTo(number(b)));
  }

  @override
  bool isChapter(Uri url) =>
      !url.hasQuery &&
      url.pathSegments.length == 2 &&
      _unicodeSlug(url.pathSegments.first) &&
      validBookId(url.pathSegments.last);

  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    if (doc.querySelector(content) == null) {
      throw _invalid;
    }
    return markup(doc, '.reader-chapter-title, $content');
  }
}
