import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../domain/source.dart';
import 'ports/madara.dart';
import 'ports/standalone.dart';
import 'ports/mtl.dart';
import 'ports/site.dart';
import 'ports/freewebnovel.dart';
import 'ports/readwn.dart';
import 'ports/cover.dart';

typedef SearchPost = Future<String> Function(Source source, String query);

typedef CoverCandidate = void Function(Source source, Uri book, Uri image);

typedef ChapterPost = Future<String> Function(
  Source source,
  String bookId, {
  required bool alternate,
});

typedef FetchText = Future<String> Function(Uri uri, {Source? source});
typedef Worker = Future<T> Function<T>(T Function() task);

Future<T> direct<T>(T Function() task) async => task();

class HtmlCatalog implements Catalog {
  HtmlCatalog({
    required this.load,
    this.worker = direct,
    this.postChapters,
    this.onCover,
    this.postSearch,
  });
  final SearchPost? postSearch;
  final CoverCandidate? onCover;
  final ChapterPost? postChapters;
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
    final String raw;
    if (source is ReadWnSource && query.isNotEmpty) {
      final submit = postSearch;
      if (submit == null) {
        throw const SourceFailure('Title search is unavailable.');
      }
      raw = await submit(source, query);
    } else {
      raw = await load(base, source: source);
    }
    final (books, candidates) = await worker(() {
      if (source is MtlSource && query.isNotEmpty) {
        return source.searchResults(raw);
      }
      final doc = html.parse(raw);
      final candidates = <Uri, Uri>{};
      final results = <Uri, RemoteBook>{};
      final filter = rules.localSearch ? query.trim().toLowerCase() : '';
      for (final item
          in doc.querySelectorAll(rules.items).take(rules.resultLimit)) {
        final url = _link(item, rules.link, base);
        final title = _label(
          item,
          rules.title,
          rules is AttributeCatalog ? rules.attribute : null,
        );
        if (filter.isNotEmpty && !title.toLowerCase().contains(filter)) {
          continue;
        }
        if (url != null && title.isNotEmpty) {
          if (listingCover(source, item, base) case final image?) {
            candidates[url] = image;
          }
          results[url] = (
            url: url,
            title: title,
            author: _label(item, rules.author),
          );
        }
      }
      return (results.values.toList(), candidates);
    });
    final callback = onCover;
    if (callback != null) {
      candidates.forEach((book, image) => callback(source, book, image));
    }
    return books;
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final url = sourceUrl(book.url.toString(), origin: source.base);
    final raw = await load(url, source: source);
    final (metadata, summary, initial, chapterId, cover) = await worker(() {
      final doc = html.parse(raw);
      // Read the inert numeric field before sanitizing away input elements.
      final chapterId = switch (source) {
        MadaraSource() => source.chapterId(doc),
        AllNovelSource() => source.novelId(doc, url),
        _ => null,
      };
      final summary = source.summary == null ? '' : _text(doc, source.summary!);
      final cover = detailCover(source, doc, url);
      final info = _metadata(doc, book, source.details, summary);
      final metadata = source is MadaraSource
          ? (
              title: info.title,
              author: source.author(doc, info.author),
              url: info.url,
            )
          : info;
      if (source is MtlSource) {
        return (
          metadata,
          summary,
          (chapters: <RemoteChapter>[], next: source.chapterList(url)),
          chapterId,
          cover,
        );
      }
      if (source is FreeWebNovel) {
        return (
          metadata,
          summary,
          (chapters: <RemoteChapter>[], next: source.pageUrl(url, 1)),
          chapterId,
          cover,
        );
      }
      if (source is ReadWnSource) {
        return (
          metadata,
          summary,
          (chapters: source.numbered(doc, url), next: null),
          chapterId,
          cover,
        );
      }
      if (source.toc case final selector?) {
        final link = _href(doc.querySelector(selector), url);
        if (link == null) {
          throw const SourceFailure('Cannot open this table of contents.');
        }
        return (
          metadata,
          summary,
          (chapters: <RemoteChapter>[], next: link),
          chapterId,
          cover,
        );
      }
      return (
        metadata,
        summary,
        _chapterPage(doc, source.chapters, url, url),
        chapterId,
        cover,
      );
    });

    var selected = initial.chapters;
    final post = postChapters;
    if (chapterId != null && source is AllNovelSource) {
      final rawArchive = await load(source.archive(chapterId), source: source);
      final options = await worker(
        () => source.options(html.parse(rawArchive)),
      );
      if (options.isNotEmpty) selected = options;
    }
    if (chapterId != null && source is MadaraSource && post != null) {
      for (final alternate in const [false, true]) {
        final fragment = await post(source, chapterId, alternate: alternate);
        final result = await worker(
          () => _chapterPage(html.parse(fragment), source.chapters, url, url),
        );
        if (result.chapters.isNotEmpty) {
          selected = result.chapters;
          break;
        }
      }
    }
    final chapters = <Uri, RemoteChapter>{
      for (final chapter in selected) chapter.url: chapter,
    };
    final visited = {url};
    var next = initial.next;
    int? totalPages;
    while (next != null && visited.add(next)) {
      if (visited.length > (source is FreeWebNovel ? 33 : 32)) {
        throw const SourceFailure(
          'The chapter list exceeds the 32-page limit.',
        );
      }
      final pageUrl = next;
      final htmlPage = await load(pageUrl, source: source);
      final page = await worker(() {
        if (source is FreeWebNovel) {
          final data = source.pageData(htmlPage);
          final number = int.parse(pageUrl.queryParameters['page']!);
          if (number > data.total ||
              totalPages != null && data.total != totalPages) {
            throw const SourceFailure('The chapter list changed. Try again.');
          }
          final parsed = _chapterPage(
            html.parse(data.html),
            source.chapters,
            source.base,
            url,
          );
          if (parsed.chapters.isEmpty || parsed.chapters.length > 200) {
            throw const SourceFailure('Invalid FreeWebNovel chapter list.');
          }
          return (
            chapters: parsed.chapters,
            next: number < data.total ? source.pageUrl(url, number + 1) : null,
            total: data.total,
          );
        }
        final parsed = _chapterPage(
          html.parse(htmlPage),
          source.chapters,
          pageUrl,
          url,
        );
        return (chapters: parsed.chapters, next: parsed.next, total: null);
      });
      totalPages = page.total;
      for (final chapter in page.chapters) {
        if (source is FreeWebNovel && chapters.containsKey(chapter.url)) {
          throw const SourceFailure(
            'Repeated chapter in the archive. Try again.',
          );
        }
        chapters.putIfAbsent(chapter.url, () => chapter);
      }
      if (chapters.length > 10000) {
        throw const SourceFailure('The chapter list exceeds 10,000 entries.');
      }
      next = page.next;
    }
    if (chapters.isEmpty) {
      throw const SourceFailure(
        'No readable chapters found. Check the source rules.',
      );
    }
    if (cover != null) onCover?.call(source, url, cover);
    final ordered = chapters.values.toList();
    return (
      book: metadata,
      summary: summary,
      chapters: source.chapters.reverse ? ordered.reversed.toList() : ordered,
    );
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    final raw = await load(
      sourceUrl(chapter.url.toString(), origin: source.base),
      source: source,
    );
    return worker(() {
      final doc = html.parse(raw);
      var text = _text(doc, source.content);
      if (source is MadaraSource) {
        text = source.chapterText(doc, text);
      }
      final heading = switch (source) {
        ReadWnSource() => '.titles h2',
        MtlSource() => 'h1.main-title',
        WbNovelSource() => '.cha-tit',
        AllNovelSource() => '.chr-title, .chapter-title, h2',
        _ => null,
      };
      if (source is ReadWnSource && text.isEmpty) {
        text = _text(doc, '.chapter-content');
      }
      if (source is AllNovelSource && text.isEmpty) {
        text = _text(
          doc,
          '#chr-content, #chapter-content, .chapter-content, .txt',
        );
      }
      if (heading != null && text.isNotEmpty) {
        final title = doc.querySelector(heading)?.text.trim() ?? '';
        if (title.isNotEmpty) text = '$title\n\n$text';
      }
      if (text.isEmpty) {
        throw const SourceFailure(
          'No chapter text found. Check the source rules.',
        );
      }
      return text;
    });
  }
}

RemoteBook _metadata(
  Document doc,
  RemoteBook book,
  DetailRules? rules,
  String summary,
) {
  if (rules == null) return book;
  final title = doc.querySelector(rules.title)?.text.trim() ?? '';
  var author = rules.author == null
      ? ''
      : doc.querySelector(rules.author!)?.text.trim() ?? '';
  if (rules is AttributeAuthor) {
    final label = doc.querySelector(rules.author!)?.attributes['title']?.trim();
    if (label != null && label.isNotEmpty) author = label;
  }
  if (rules.byline case final prefix?) {
    for (final line in summary.split('\n')) {
      if (line.toLowerCase().startsWith(prefix.toLowerCase())) {
        author = line.substring(prefix.length).trim();
        break;
      }
    }
  }
  return (
    url: book.url,
    title: title.isEmpty ? book.title : title,
    author: author.isEmpty ? book.author : author,
  );
}

/// Parse inert markup once and expose only paragraph text to the reader.
String sourceHtmlText(String raw, {String selector = 'body'}) =>
    _text(html.parse(raw), selector);

String _text(Document doc, String selector) {
  for (final node in doc.querySelectorAll(
    'script,style,noscript,iframe,template,object,embed,svg,math,'
    'audio,video,canvas,button,input,select,textarea,[hidden],[aria-hidden="true"]',
  )) {
    node.remove();
  }
  final content = doc.querySelectorAll(selector);
  final pending = content.toSet();
  final result = StringBuffer();
  void append(Node node, int depth) {
    if (depth > 160) {
      throw const SourceFailure('The page markup is too deeply nested.');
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
        const {'p', 'br', 'div', 'li', 'blockquote'}.contains(node.localName)) {
      result.writeln();
    }
  }

  for (final node in content) {
    if (!pending.contains(node)) continue;
    append(node, 0);
    result.writeln();
  }
  return result
      .toString()
      .split('\n')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join('\n\n');
}

({List<RemoteChapter> chapters, Uri? next}) _chapterPage(
  Document doc,
  ChapterRules rules,
  Uri base,
  Uri book,
) {
  final items = <Uri, RemoteChapter>{};
  final root = book.path.endsWith('/') ? book.path : '${book.path}/';
  for (final item in doc.querySelectorAll(rules.items)) {
    final url = _link(item, rules.link, base);
    if (url == null) continue;
    if (rules.nextWithinBook != null &&
        (!url.path.startsWith(root) || url.path == root)) {
      continue;
    }
    final nested = rules is AttributeChapters
        ? _label(item, rules.nestedTitle)
        : '';
    final title = nested.isNotEmpty
        ? nested
        : _label(
            item,
            rules.title,
            rules is AttributeChapters ? 'title' : null,
          );
    if (title.isNotEmpty) {
      if (rules is AttributeChapters &&
          rules.unique &&
          items.containsKey(url)) {
        throw const SourceFailure(
          'Repeated chapter in the archive. Try again.',
        );
      }
      items.putIfAbsent(url, () => (title: title, url: url));
    }
    if (items.length > 10000) {
      throw const SourceFailure('The chapter list exceeds 10,000 entries.');
    }
  }
  final selector = rules.nextWithinBook;
  final next = selector == null
      ? null
      : _href(doc.querySelector(selector), base);
  return (
    chapters: items.values.toList(),
    next: next != null && next.path.startsWith('${root}page/') ? next : null,
  );
}

Element? _field(Element item, String selector) =>
    selector == 'self' ? item : item.querySelector(selector);
String _label(Element item, String? selector, [String? attribute]) {
  if (selector == null) return '';
  final node = _field(item, selector);
  final label = attribute == null ? null : node?.attributes[attribute]?.trim();
  return label == null || label.isEmpty ? node?.text.trim() ?? '' : label;
}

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
