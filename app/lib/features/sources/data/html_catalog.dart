import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../domain/source.dart';

typedef FetchText = Future<String> Function(Uri uri);
typedef Worker = Future<T> Function<T>(T Function() task);

Future<T> direct<T>(T Function() task) async => task();

class HtmlCatalog implements Catalog {
  HtmlCatalog({required this.load, this.worker = direct});
  final FetchText load;
  final Worker worker;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    final rules = query.isEmpty ? source.browse : source.search;
    if (rules == null) throw const SourceFailure('Enter a search term.');
    final base = sourceUrl(
      rules.request(query, page),
      base: source.base,
      origin: source.base,
    );
    final raw = await load(base);
    return worker(() {
      final doc = html.parse(raw);
      final results = <Uri, RemoteBook>{};
      for (final item in doc.querySelectorAll(rules.items).take(250)) {
        final url = _link(item, rules.link, base);
        final title = _label(item, rules.title);
        if (url != null && title.isNotEmpty) {
          results[url] = (
            url: url,
            title: title,
            author: _label(item, rules.author),
          );
        }
      }
      return results.values.toList();
    });
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final raw = await load(sourceUrl(book.url.toString(), origin: source.base));
    final (summary, toc, chapters) = await worker(() {
      final doc = html.parse(raw);
      final summary = source.summary == null
          ? ''
          : doc.querySelector(source.summary!)?.text.trim() ?? '';
      final toc = source.toc == null
          ? null
          : _href(doc.querySelector(source.toc!), book.url);
      if (source.toc != null && toc == null) {
        throw const SourceFailure('Cannot open this table of contents.');
      }
      return (
        summary,
        toc,
        toc == null ? _chapters(doc, source.chapters, book.url) : null,
      );
    });
    if (chapters != null) return (summary: summary, chapters: chapters);
    final chapterList = await load(toc!);
    return (
      summary: summary,
      chapters: await worker(
        () => _chapters(html.parse(chapterList), source.chapters, toc),
      ),
    );
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    final raw = await load(
      sourceUrl(chapter.url.toString(), origin: source.base),
    );
    return worker(() {
      final doc = html.parse(raw);
      for (final node in doc.querySelectorAll(
        'script,style,noscript,iframe,template',
      )) {
        node.remove();
      }
      final content = doc.querySelectorAll(source.content);
      final pending = content.toSet();
      final result = StringBuffer();
      void append(Node node, int depth) {
        if (depth > 160) {
          throw const SourceFailure('The chapter markup is too deeply nested.');
        }
        pending.remove(node);
        if (node is Text) {
          result.write(node.data);
          return;
        }
        for (final child in node.nodes) {
          append(child, depth + 1);
        }
        if (node is Element &&
            const {
              'p',
              'br',
              'div',
              'li',
              'blockquote',
            }.contains(node.localName)) {
          result.writeln();
        }
      }

      for (final node in content) {
        if (!pending.contains(node)) continue;
        append(node, 0);
        result.writeln();
      }
      final text = result
          .toString()
          .split('\n')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .join('\n\n');
      if (text.isEmpty) {
        throw const SourceFailure(
          'No chapter text found. Check the source rules.',
        );
      }
      return text;
    });
  }
}

List<RemoteChapter> _chapters(Document doc, ChapterRules rules, Uri base) {
  final result = <Uri, RemoteChapter>{};
  for (final item in doc.querySelectorAll(rules.items)) {
    final url = _link(item, rules.link, base);
    final title = _label(item, rules.title);
    if (url != null && title.isNotEmpty) result[url] = (title: title, url: url);
  }
  if (result.isEmpty) {
    throw const SourceFailure(
      'No readable chapters found. Check the source rules.',
    );
  }
  final chapters = result.values.toList();
  return rules.reverse ? chapters.reversed.toList() : chapters;
}

Element? _field(Element item, String selector) =>
    selector == 'self' ? item : item.querySelector(selector);
String _label(Element item, String? selector) =>
    selector == null ? '' : _field(item, selector)?.text.trim() ?? '';
Uri? _link(Element item, String selector, Uri base) =>
    _href(_field(item, selector), base);
Uri? _href(Element? link, Uri base) {
  final path = link?.attributes['href']?.trim();
  if (path == null || path.isEmpty || path.startsWith('#')) return null;
  try {
    return sourceUrl(path, base: base, origin: base);
  } on FormatException {
    return null;
  }
}
