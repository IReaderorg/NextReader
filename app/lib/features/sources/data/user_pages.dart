part of 'html_catalog.dart';

/// Follow only the configured next-page element on the approved site. A bad
/// continuation cannot quietly turn a partial chapter into an offline copy.
Uri? _continuation(Document document, String? selector, Uri base) {
  if (selector == null) return null;
  final link = document.querySelector(selector);
  if (link == null) return null;
  final uri = _href(link, base);
  if (uri == null || uri.path.startsWith('/.nextreader/')) {
    throw const SourceFailure('The next page is not on the approved website.');
  }
  return uri;
}

ChapterSlice _userDirectory(
  Document doc,
  UserSource source,
  Uri base,
  Uri book,
) {
  final page = _chapterPage(doc, source.chapters, base, book);
  return (
    chapters: page.chapters,
    total: null,
    next: _continuation(doc, source.nextToc, base),
  );
}

Future<String> _userChapter(
  UserSource source,
  Uri first,
  FetchText load,
  Worker worker,
) async {
  final pages = <Uri>{};
  final parts = <String>[];
  var budget = 4 * 1024 * 1024;
  Uri? next = first;
  while (next != null) {
    final page = next;
    if (pages.length >= 8 || !pages.add(page)) {
      throw const SourceFailure('The chapter repeats or exceeds eight pages.');
    }
    final raw = await load(page, source: source);
    final (text, following, size) = await worker(() {
      final doc = html.parse(raw);
      final continuation = _continuation(doc, source.nextContent, page);
      if (source.purify case final selector?) {
        for (final node in userMatches(doc, selector).toList()) {
          node.remove();
        }
      }
      final value = _text(doc, source.content);
      if (value.isEmpty) {
        throw const SourceFailure(
          'No chapter text found. Check the source rules.',
        );
      }
      return (value, continuation, utf8.encode(value).length);
    });
    budget -= size + (parts.isEmpty ? 0 : 2);
    if (budget < 0) {
      throw const SourceFailure('This chapter exceeds the text limit.');
    }
    parts.add(text);
    next = following;
  }
  return parts.join('\n\n');
}
