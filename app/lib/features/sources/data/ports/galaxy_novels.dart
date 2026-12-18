part of 'structured.dart';

final class _GalaxyNovels extends StructuredSource {
  _GalaxyNovels(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: AttributeCatalog(
            '/novels/page/{page}/?sort=popular&period=month',
            'article.wor-novel-card',
            'h3 > a',
            first: '/novels/?sort=popular&period=month',
          ),
          SourceOrder.newest: AttributeCatalog(
            '/recent/?recent_page={page}',
            'article.wor-novel-card',
            'h3 > a',
            first: '/recent/',
          ),
          SourceOrder.latest: _Listing('/', 'article.wor-latest-item'),
        },
        search: const _Listing(
          '/library/?q={query}',
          'article.wor-library-card, article.wor-novel-card',
        ),
        chapters: const ChapterRules('chapters', 'title', 'url', false),
        content: '.wor-reader-text-surface, .wor-reading-page__content, [itemprop=text]',
      );

  static const _cache = '/wp-content/uploads/wor-reader-cache/search/';
  static const _manifest = '${_cache}manifest.json';

  @override
  (PortCards, String?) listing(
    String raw,
    String query,
    CatalogRules rules,
    int page,
    String? index,
  ) => (cards(rows(raw, query.isNotEmpty, selector: rules.items), query), null);

  @override
  Iterable<PortRow> rows(String raw, bool search, {String? selector}) sync* {
    final doc = html.parse(raw);
    final items = selector ?? (search ? this.search!.items : browse!.items);
    for (final card in doc.querySelectorAll(items).take(250)) {
      final link = card.querySelector(
        search ? 'h2.wor-library-card__title > a, h3 > a' : 'h3 > a',
      );
      final image = card.querySelector(
        'a.wor-library-card__cover > img, a.wor-novel-card__cover > img, a.wor-latest-item__cover > img, a.wor-latest-card__cover > img, img.wor-cover-img',
      );
      yield {
        'url': link?.attributes['href'],
        'title': link?.text,
        'cover': _fallback(
          image?.attributes['data-src'],
          _string(image?.attributes['src']),
        ),
      };
    }
  }

  bool _novel(Uri url) {
    final parts = url.pathSegments;
    return !url.hasQuery &&
        (parts.length == 2 || parts.length == 3 && parts.last.isEmpty) &&
        parts.first == 'novel' &&
        _unicodeSlug(parts[1]);
  }

  @override
  RemoteBook? book(PortRow row) {
    final url = publicLink(row['url']);
    return url != null && _novel(url)
        ? (url: url, title: _string(row['title']), author: '')
        : null;
  }

  @override
  Uri? cover(PortRow row) => publicLink(row['cover']);

  @override
  Uri detailsUrl(Uri url) => _novel(url) ? url : throw _invalid;

  Uri _chapterIndex(String id) => validBookId(id)
      ? base.resolve('/wp-json/wor-reader/v1/offline/novels/$id')
      : throw _invalid;

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final doc = html.parse(raw);
    final id = _string(
      doc.querySelector('[data-novel-id]')?.attributes['data-novel-id'],
    );
    final title = _string(doc.querySelector('h1')?.text);
    if (title.isEmpty) {
      throw _invalid;
    }
    final author = _string(
      doc.querySelector('.wor-single-hero__meta-text span')?.text,
    );
    return (
      book: (url: bookUrl, title: title, author: author),
      summary: _string(doc.querySelector('.wor-single-summary__text')?.text),
      cover: publicLink(
        doc
            .querySelector('.wor-single-hero__cover img, img.wor-cover-img')
            ?.attributes['src'],
      ),
      chapters: const [],
      pages: [id.isEmpty ? base.resolve(_manifest) : _chapterIndex(id)],
    );
  }

  @override
  bool metadataPage(Uri page) => page.path.startsWith(_cache);

  @override
  ChapterSlice nextChapters(String raw, Uri book, Uri page) {
    if (!metadataPage(page)) return super.nextChapters(raw, book, page);
    final data = portJson(raw);
    final Uri next;
    if (page.path == _manifest) {
      final index = publicLink(data['index'], rejectFragments: true);
      if (index == null ||
          index.hasQuery ||
          !index.path.startsWith(_cache) ||
          !RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,120}\.json$')
              .hasMatch(index.path.substring(_cache.length))) {
        throw _invalid;
      }
      next = index;
    } else {
      final matches = <String>{};
      for (final row in _rows(data['items'])) {
        final url = publicLink(row['u']);
        if (url != null &&
            _novel(url) &&
            url.pathSegments[1] == book.pathSegments[1] &&
            !unavailableRow(row)) {
          matches.add(row['id'].toString());
        }
      }
      if (matches.length != 1) {
        throw _invalid;
      }
      next = _chapterIndex(matches.single);
    }
    return (chapters: const [], next: next, total: null);
  }

  @override
  List<RemoteChapter> additional(String raw, Uri book, Uri page) {
    final chapters = <(int, int, RemoteChapter)>[];
    final seen = <Uri>{};
    for (final (index, row) in _rows(portJson(raw)['chapters']).indexed) {
      if (row['access'] != 'public' || unavailableRow(row)) {
        continue;
      }
      final url = publicLink(row['url'], rejectFragments: true);
      if (url == null ||
          !isChapter(url) ||
          url.pathSegments[1] != book.pathSegments[1] ||
          !seen.add(url)) {
        throw _invalid;
      }
      final position =
          double.tryParse(
            (row['position'] ?? row['order'] ?? row['number']).toString(),
          ) ??
          (index + 1).toDouble();
      if (!position.isFinite || position < 0 || position > 100000000) {
        throw _invalid;
      }
      final title = [
        _string(row['label']),
        _string(row['title']),
      ].where((v) => v.isNotEmpty).join(' : ');
      chapters.add((
        position.toInt(),
        index,
        (url: url, title: title.isEmpty ? 'الفصل ${position.toInt()}' : title),
      ));
    }
    chapters.sort(
      (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1),
    );
    return chapters.map((row) => row.$3).toList();
  }

  @override
  bool isChapter(Uri url) {
    final segments = url.pathSegments;
    return !url.hasQuery &&
        segments.length >= 3 &&
        segments.length <= 5 &&
        segments.first == 'novel' &&
        _unicodeSlug(segments[1]) &&
        segments[2].startsWith('chapter-') &&
        _unicodeSlug(segments[2]) &&
        (segments.length < 4 ||
            segments[3].isEmpty ||
            _unicodeSlug(segments[3])) &&
        (segments.length < 5 || segments.last.isEmpty);
  }

  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    final body = doc.querySelector(content);
    if (body == null) {
      throw _invalid;
    }
    for (final p in body.querySelectorAll('p')) {
      if (p.text.contains('يرجى تفعيل JavaScript')) p.remove();
    }
    for (final node in doc.querySelectorAll('[data-public-text]')) {
      node.attributes.remove('data-public-text');
    }
    body.attributes['data-public-text'] = '';
    final text = markup(
      doc,
      body.querySelector('p') != null
          ? '[data-public-text] p'
          : '[data-public-text]',
    );
    return text.contains('يرجى تفعيل JavaScript') ? '' : text;
  }
}
