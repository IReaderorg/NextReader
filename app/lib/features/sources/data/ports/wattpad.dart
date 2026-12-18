part of 'structured.dart';

const _fields =
    'id,title,description,cover,url,user,completed,mature,tags,paidModel';
const _stories =
    '/v4/stories?limit=20&offset={page}&fields=stories($_fields),nextUrl';

final class _Stories extends CatalogRules {
  const _Stories({bool search = false})
    : super(
        search ? '$_stories&query={query}' : _stories,
        'stories',
        'title',
        'url',
        'user',
      );
  @override
  String request(String query, int page) =>
      super.request(query, (page - 1) * 20);
}

final class _Wattpad extends StructuredSource {
  _Wattpad(super.entry, super.site)
    : super(
        listings: const {SourceOrder.popular: _Stories()},
        search: const _Stories(search: true),
        chapters: const ChapterRules('parts', 'title', 'url', false),
        content: 'article.story-part .part-content .panel-reading p[data-p-id]',
      );
  static final _story = RegExp(r'^/story/([1-9][0-9]{0,18})(?:-[^/?#]*)?$');
  static final _part = RegExp(r'^/([1-9][0-9]{0,18})(?:-[^/?#]*)?$');
  String? _id(Uri url, RegExp route) =>
      url.hasQuery ? null : route.firstMatch(url.path)?.group(1);
  Uri? link(PortRow row, RegExp route) {
    final raw = _string(row['url']);
    if (!raw.startsWith('${base.origin}/') || raw.contains('#')) return null;
    final uri = Uri.tryParse(raw);
    return uri != null &&
            uri.origin == base.origin &&
            raw == uri.toString() &&
            _id(uri, route) == row['id'].toString()
        ? uri
        : null;
  }

  @override
  Iterable<PortRow> rows(String raw, bool search) =>
      _rows(portJson(raw)['stories']);
  @override
  RemoteBook? book(PortRow row) {
    final id = row['id'].toString();
    if (!validBookId(id)) return null;
    return (
      title: _string(row['title']),
      url: link(row, _story) ?? base.resolve('/story/$id'),
      author: _nested(row['user'], 'name'),
    );
  }

  @override
  Uri? cover(PortRow row) => publicLink(_string(row['cover']));
  @override
  Uri detailsUrl(Uri url) {
    final id = _id(url, _story);
    if (id == null) {
      throw _invalid;
    }
    return base.resolve(
      '/api/v3/stories/$id?fields=$_fields,parts(id,title,url,paid,locked,isPaid,isLocked)',
    );
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final row = portJson(raw);
    final info = book(row);
    if (info == null ||
        info.title.isEmpty ||
        unavailableRow(row) ||
        row['id'].toString() != _id(bookUrl, _story)) {
      throw _invalid;
    }
    final chapters = <Uri, RemoteChapter>{};
    for (final (i, item) in _rows(row['parts']).indexed) {
      if (unavailableRow(item)) continue;
      final uri = link(item, _part);
      if (uri == null) continue;
      chapters.putIfAbsent(
        uri,
        () => (title: _fallback(item['title'], 'Part ${i + 1}'), url: uri),
      );
    }
    return (
      book: (title: info.title, author: info.author, url: bookUrl),
      summary: _string(row['description']),
      cover: cover(row),
      chapters: chapters.values.toList(),
      pages: const [],
    );
  }

  @override
  bool isChapter(Uri url) => _id(url, _part) != null;
  @override
  String read(String raw, ParseMarkup markup) =>
      markup(html.parse(raw), content);
}
