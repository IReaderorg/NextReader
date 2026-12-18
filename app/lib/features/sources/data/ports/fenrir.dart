part of 'structured.dart';

const _series = '/api/series/filter?page={page}&per_page=20';
const _popular = '$_series&status=any&order=popular';

/// The English editions point to one publisher. Their IDs and title-search
/// queries differ. Chapter groups stay part of the stable reading path.
final class _Fenrir extends StructuredSource {
  _Fenrir(super.entry, super.site)
    : super(
        listings: {
          SourceOrder.popular: const _Listing(_popular, 'data'),
          SourceOrder.latest: const _Listing(
            '$_series&status=any&order=latest',
            'data',
          ),
        },
        search: _Listing(
          '${site.name == "FenrirRealm" ? _popular : _series}&search={query}',
          'data',
        ),
        chapters: const ChapterRules('chapters', 'title', 'number', false),
        content: '[id^="reader-area-"] p, [id^="reader-area-"] div.paragraph, [id^="reader-area-"] div.text',
      );
  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(portJson(raw)['data']);
  @override
  RemoteBook? book(PortRow row) {
    final slug = _string(row['slug']);
    if (!_slug(slug)) return null;
    return (
      url: base.resolve('/series/$slug'),
      title: _string(row['title']),
      author: '',
    );
  }

  @override
  Uri? cover(PortRow row) => publicLink(_string(row['cover']));
  @override
  Uri detailsUrl(Uri url) {
    if (url.hasQuery ||
        !RegExp(r'^/series/[A-Za-z0-9_-]{1,256}$').hasMatch(url.path)) {
      throw _invalid;
    }
    return url;
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final doc = html.parse(raw);
    final title = markup(doc, 'h1.my-2');
    if (title.isEmpty) {
      throw _invalid;
    }
    final author = markup(doc, 'div.flex-1 > div.mb-3 > a.inline-flex');
    return (
      book: (title: title, author: author, url: bookUrl),
      summary: markup(doc, 'div.overflow-hidden.transition-all p'),
      cover: publicLink(
        doc.querySelector('img.rounded-md')?.attributes['src'] ?? '',
      ),
      chapters: const [],
      pages: [
        base.resolve('/api/novels/chapter-list/${bookUrl.pathSegments.last}'),
      ],
    );
  }

  @override
  List<RemoteChapter> additional(String raw, Uri book, Uri page) {
    final chapters = <Uri, ({int volume, int number, RemoteChapter item})>{};
    final prefix = RegExp(r'^chapter [0-9]+ . ', caseSensitive: false);
    for (final row in _rows(portArray(raw))) {
      if (unavailableRow(row)) continue;
      final number = row['number'];
      if (number is! int || number < 0 || number > 2147483647) {
        continue;
      }
      final group = row['group'];
      final slug = _nested(group, 'slug');
      final index = group is PortRow ? group['index'] : null;
      if (index != null && (index is! int || index < 0 || index > 2147483647)) {
        continue;
      }
      if (group != null && (group is! PortRow || !_slug(slug))) {
        continue;
      }
      final path = slug.isEmpty ? '' : '/$slug';
      final url = book.replace(path: '${book.path}$path/chapter-$number');
      final label = '${index == null ? "" : "Vol $index "}Chapter $number';
      final text = _string(row['title']).replaceFirst(prefix, '').trim();
      final title = text.isEmpty || text.toLowerCase() == 'chapter $number'
          ? label
          : '$label - $text';
      chapters.putIfAbsent(
        url,
        () => (
          volume: index is int ? index : 0,
          number: number,
          item: (title: title, url: url),
        ),
      );
    }
    final result = chapters.values.toList();
    result.sort(
      (a, b) => a.volume == b.volume
          ? a.number.compareTo(b.number)
          : a.volume.compareTo(b.volume),
    );
    return result.map((value) => value.item).toList();
  }

  @override
  bool isChapter(Uri url) =>
      !url.hasQuery &&
      RegExp(
        r'^/series/[a-zA-Z0-9_-]{1,256}/(?:[a-zA-Z0-9_-]{1,256}/)?chapter-[0-9]{1,10}$',
      ).hasMatch(url.path);
  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    for (final ad in doc.querySelectorAll('.ads,.advertisement')) {
      ad.remove();
    }
    final text = markup(doc, content);
    return text.isEmpty ? markup(doc, '[id^="reader-area-"]') : text;
  }
}
