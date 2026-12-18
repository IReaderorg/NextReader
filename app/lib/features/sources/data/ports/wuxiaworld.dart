part of 'structured.dart';

/// The official catalog provides active and free flags. Listings with an
/// unknown entitlement stay out of the public reader.
final class _Wuxiaworld extends StructuredSource {
  _Wuxiaworld(super.entry, super.site)
    : super(
        listings: const {SourceOrder.popular: _Listing('/api/novels', 'items')},
        search: const _Listing('/api/novels/search?query={query}', 'items'),
        chapters: const ChapterRules(
          'div.MuiCollapse-root.MuiCollapse-vertical.MuiCollapse-entered.ww-c4sutr > div > div > div > div > div > div > a',
          'span span',
          'self',
          false,
        ),
        content: '.max-w-none p',
      );

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(portJson(raw)['items'])
          .where((row) => row['isFree'] == true && row['active'] == true);

  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    if (!_slug(slug)) return null;
    return (
      url: base.resolve('/novel/$slug'),
      title: _string(row['name']),
      author: _string(row['authorName']),
    );
  }

  @override
  Uri? cover(PortRow row) => publicLink(_string(row['coverUrl']));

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
    final doc = html.parse(raw);
    final title = doc.querySelector('h1.MuiTypography-root')?.text.trim() ?? '';
    if (title.isEmpty) {
      throw _invalid;
    }
    final author =
        doc
            .querySelector('div.mx-auto.text-center.my-0:nth-child(2)')
            ?.text
            .trim() ??
        '';
    final entries = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      if (a.attributes['aria-disabled'] == 'true' ||
          a.attributes['data-locked'] == 'true' ||
          a.classes.contains('locked') ||
          a.classes.contains('premium') ||
          a.querySelector('[data-testid="LockIcon"], .locked') != null) {
        continue;
      }
      final key = publicLink(a.attributes['href'] ?? '');
      final name = a.querySelector(chapters.title)?.text.trim() ?? '';
      if (key == null ||
          name.isEmpty ||
          !isChapter(key) ||
          !key.path.startsWith('${bookUrl.path}/')) {
        continue;
      }
      entries[key] = (title: name, url: key);
      if (entries.length > 10000) {
        throw _invalid;
      }
    }
    final poster =
        doc
            .querySelector('.MuiGrid-container .MuiGrid-root img')
            ?.attributes['src'] ??
        '';
    return (
      book: (url: bookUrl, title: title, author: author),
      summary: markup(doc, '.fr-view.prose p:nth-child(1)'),
      cover: publicLink(poster),
      chapters: entries.values.toList(),
      pages: const [],
    );
  }

  @override
  bool isChapter(Uri url) {
    final parts = url.pathSegments;
    return !url.hasQuery &&
        parts.length == 3 &&
        parts.first == 'novel' &&
        parts.every(_slug);
  }

  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    if (doc.querySelector('.paywall, [data-locked="true"]') != null) {
      throw _invalid;
    }
    final body = markup(doc, content);
    final heading =
        doc
            .querySelector(
              'h4.MuiTypography-root.MuiTypography-h4 > span:nth-child(1)',
            )
            ?.text
            .trim() ??
        '';
    return body.isEmpty || heading.isEmpty ? body : '$heading\n\n$body';
  }
}
