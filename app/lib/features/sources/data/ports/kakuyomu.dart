part of 'structured.dart';

/// A reference is a key into this response, never a URL. Resolve one level
/// only so a cycle cannot trigger unbounded recursion or another request.
final class _Kakuyomu extends StructuredSource {
  _Kakuyomu(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: _Listing(
            '/rankings/all/entire?work_variation=all&page={page}',
            'rankedWorks',
          ),
        },
        search: const _Listing('/search?q={query}&page={page}', 'searchWorks'),
        chapters: const ChapterRules('episodeUnions', 'title', 'id', false),
        content: '.widget-episodeBody',
      );
  static final _number = RegExp(r'^[0-9]{1,32}$');
  static final _work = RegExp(r'^/works/([0-9]{1,32})$');

  PortRow? _resolve(PortRow state, Object? value) {
    if (value is! PortRow) return null;
    final ref = _string(value['__ref']);
    final result = ref.isEmpty ? value : state[ref];
    return result is PortRow ? result : null;
  }

  PortRow _withAuthor(PortRow state, PortRow row) {
    final author = _resolve(state, row['author']);
    return {
      ...row,
      'byline': _fallback(
        row['alternateAuthorName'],
        _fallback(author?['activityName'], _string(author?['name'])),
      ),
    };
  }

  @override
  Iterable<PortRow> rows(String raw, bool search) sync* {
    final doc = html.parse(raw);
    final state = _nextProps(doc)?['__APOLLO_STATE__'];
    if (state is PortRow) {
      final root = state['ROOT_QUERY'];
      if (root is PortRow) {
        for (final item in root.entries) {
          if (!item.key.startsWith('rankedWorks(') &&
              !item.key.startsWith('searchWorks(')) {
            continue;
          }
          final results = item.value;
          if (results is! PortRow || results['nodes'] is! List) break;
          final visited = <PortRow>{};
          for (final ref in _rows(results['nodes'])) {
            final work = _resolve(state, ref);
            if (work != null && visited.add(work)) {
              yield _withAuthor(state, work);
            }
          }
          return;
        }
      }
    }
    for (final link in doc.querySelectorAll(
      'h3 a[href^="/works/"], a.widget-workCard-titleLabel',
    )) {
      final href = link.attributes['href'] ?? '';
      final path = href.startsWith(base.origin)
          ? href.substring(base.origin.length)
          : href;
      final id = _work.firstMatch(path)?.group(1);
      if (id != null) yield {'id': id, 'title': link.text.trim()};
    }
  }

  @override
  RemoteBook? book(PortRow row) {
    final id = _string(row['id']);
    if (!_number.hasMatch(id)) return null;
    return (
      title: _string(row['title']),
      url: base.resolve('/works/$id'),
      author: _string(row['byline']),
    );
  }

  @override
  Uri? cover(PortRow row) => publicLink(
    _fallback(row['adminCoverImageUrl'], _string(row['ogImageUrl'])),
  );

  @override
  Uri detailsUrl(Uri url) {
    if (url.hasQuery || !_work.hasMatch(url.path)) {
      throw _invalid;
    }
    return url;
  }

  @override
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup) {
    final state = _map(_nextProps(html.parse(raw))?['__APOLLO_STATE__']);
    final work = _map(state['Work:${bookUrl.pathSegments.last}']);
    final info = verified(_withAuthor(state, work), bookUrl);
    final episodes = <String, RemoteChapter>{};
    final visited = <PortRow>{};
    for (final ref in _rows(work['tableOfContentsV2'])) {
      final group = _resolve(state, ref);
      if (group == null || !visited.add(group) || unavailableRow(group)) {
        continue;
      }
      final heading = _nested(_resolve(state, group['chapter']), 'title');
      for (final key in _rows(group['episodeUnions'] ?? [])) {
        final row = _resolve(state, key);
        if (row == null ||
            row['__typename'] != 'Episode' ||
            unavailableRow(row)) {
          continue;
        }
        final id = _string(row['id']), title = _string(row['title']);
        if (!_number.hasMatch(id) ||
            title.isEmpty ||
            episodes.containsKey(id)) {
          continue;
        }
        episodes[id] = (
          url: base.resolve('${bookUrl.path}/episodes/$id'),
          title: heading.isEmpty ? title : '$heading - $title',
        );
      }
    }
    return (
      book: info,
      summary: _string(work['introduction']),
      cover: cover(work),
      chapters: episodes.values.toList(),
      pages: const [],
    );
  }

  @override
  bool isChapter(Uri url) =>
      !url.hasQuery &&
      RegExp(r'^/works/[0-9]{1,32}/episodes/[0-9]{1,32}$').hasMatch(url.path);
  @override
  String read(String raw, ParseMarkup markup) {
    final doc = html.parse(raw);
    for (final note in doc.querySelectorAll('rp,rt')) {
      note.remove();
    }
    for (final image in doc.querySelectorAll('img')) {
      image.replaceWith(Element.tag('br'));
    }
    final article = markup(doc, content);
    if (article.isEmpty) {
      throw _invalid;
    }
    final heading = markup(doc, '.chapterTitle, .widget-episodeTitle');
    return heading.isEmpty ? article : '$heading\n\n$article';
  }
}
