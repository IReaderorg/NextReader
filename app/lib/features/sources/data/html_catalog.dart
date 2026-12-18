import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../domain/source.dart';
import '../domain/user_source.dart';
import 'user_selectors.dart';
import 'ports/madara.dart';
import 'ports/kays_translations.dart';
import 'ports/wuxia_site_co.dart';
import 'ports/novels_online.dart';
import 'ports/turkish_archive.dart';
import 'ports/chinese.dart';
import 'ports/archive.dart';
import 'ports/structured.dart';
import 'ports/full.dart';
import 'ports/regional.dart';
import 'ports/public.dart';
import 'ports/standalone.dart';
import 'ports/mtl.dart';
import 'ports/site.dart';
import 'ports/freewebnovel.dart';
import 'ports/readwn.dart';
import 'ports/cover.dart';

part 'ports/chapter_pages.dart';
part 'user_pages.dart';

typedef ListingPost = Future<String> Function(
  Source source,
  CatalogRules listing,
  int page,
);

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

class HtmlCatalog implements OrderedCatalog {
  HtmlCatalog({
    required this.load,
    this.worker = direct,
    this.postChapters,
    this.onCover,
    this.postSearch,
    this.postArchive,
    this.postListing,
  });
  final ListingPost? postListing;
  final ArchivePost? postArchive;
  final SearchPost? postSearch;
  final CoverCandidate? onCover;
  final ChapterPost? postChapters;
  final FetchText load;
  final Worker worker;
  final _cursors = PortCursors();

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    final rules = query.isEmpty ? source.browse : source.search;
    if (rules == null) throw const SourceFailure('Enter a search term.');
    return _browse(source, rules, query, page);
  }

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    final rules = source is OrderedSource ? source.listings[order] : null;
    if (rules == null) {
      throw const SourceFailure('This source does not provide that list.');
    }
    return _browse(source, rules, '', page);
  }

  Future<List<RemoteBook>> _browse(
    Source source,
    CatalogRules rules,
    String query,
    int page,
  ) async {
    final base = sourceUrl(
      rules.request(query, page),
      base: source.base,
      origin: source.base,
    );
    if (source is StructuredSource) {
      final cursor = source.usesCursors
          ? _cursors.begin(source, base, page)
          : null;
      if (source.usesCursors && cursor == null) return [];
      final data = await load(cursor?.url ?? base, source: source);
      final indexUrl = source.indexFor(rules);
      final index = indexUrl == null
          ? null
          : await load(
              sourceUrl(indexUrl.toString(), origin: source.base),
              source: source,
            );
      final ((books, covers), next) = await worker(
        () => source.listing(data, query, rules, page, index),
      );
      cursor?.advance(next);
      return _publish(source, books, covers);
    }
    final String raw;
    if (source is KaysTranslations &&
        query.isNotEmpty &&
        (query.trim().length < 2 || page != 1)) {
      return [];
    }
    if (query.isEmpty &&
        (source is WuxiaSiteCo ||
            source is KaysTranslations && source.needsForm(rules, page))) {
      final submit = postListing;
      if (submit == null) {
        throw const SourceFailure('Public listings are unavailable.');
      }
      if (source is KaysTranslations) {
        final home = await load(base, source: source);
        final listing = await worker(
          () => source.prepare(html.parse(home), rules),
        );
        final reply = await submit(source, listing, page);
        raw = await worker(() => source.grid(reply));
      } else {
        raw = await submit(source, rules, page);
      }
    } else if (source is TurkishSource && source.requiresForm(query, page)) {
      final submit = postArchive;
      if (submit == null) {
        throw const SourceFailure('Public archive forms are unavailable.');
      }
      final home = await load(base, source: source);
      final form = await worker(() => source.listingForm(home, query, page));
      final response = await submit(source, form);
      raw = await worker(() => source.results(response, page));
    } else if ((source is ReadWnSource ||
            source is Shu69Source ||
            source is NovelsOnline ||
            source is KaysTranslations) &&
        query.isNotEmpty) {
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
      if (source is KaysTranslations && query.isNotEmpty) {
        return source.searchResults(raw);
      }
      final doc = html.parse(raw);
      final candidates = <Uri, Uri>{};
      final results = <Uri, RemoteBook>{};
      final filter = rules.localSearch ? query.trim().toLowerCase() : '';
      for (final item
          in doc.querySelectorAll(rules.items).take(rules.resultLimit)) {
        final resolved =
            _link(item, rules.link, base) ??
            (source is RegionalSource ? source.mediaLink(item) : null);
        final label = _label(
          item,
          rules.title,
          rules is AttributeCatalog ? rules.attribute : null,
        );
        var (url, title) = source is ArchiveSource
            ? source.card(item, base, resolved, label)
            : (resolved, label);
        if (title.isEmpty &&
            source is RegionalSource &&
            source.name == 'Rewayahfans' &&
            url != null) {
          final pieces = url.pathSegments.where((s) => s.isNotEmpty);
          if (pieces.isNotEmpty) title = pieces.last.replaceAll('-', ' ');
        }
        if (filter.isNotEmpty && !title.toLowerCase().contains(filter)) {
          continue;
        }
        if (source is MadaraSource &&
            source.scoped &&
            url != null &&
            !url.path.startsWith('/novel/')) {
          continue;
        }
        if (url != null && title.isNotEmpty) {
          if (listingCover(source, item, base, rules: rules)
              case final image?) {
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
    return _publish(source, books, candidates);
  }

  List<RemoteBook> _publish(
    Source source,
    List<RemoteBook> books,
    Map<Uri, Uri> candidates,
  ) {
    final callback = onCover;
    if (callback != null) {
      candidates.forEach((book, image) => callback(source, book, image));
    }
    return books;
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final url = sourceUrl(book.url.toString(), origin: source.base);
    if (source is ArchiveSource && source.bookLink(url) != url) {
      throw const SourceFailure('Invalid book address.');
    }
    if (source is StructuredSource) return _structuredDetails(source, url);
    final raw = await load(url, source: source);
    final (
      metadata,
      summary,
      initial,
      chapterId,
      cover,
      form,
    ) = await worker(() {
      final doc = html.parse(raw);
      // Read the inert numeric field before sanitizing away input elements.
      final chapterId = switch (source) {
        MadaraSource() => source.chapterId(doc, url),
        AllNovelSource() => source.novelId(doc, url),
        PublicSource() => source.postToken(url),
        _ => null,
      };
      if (source is MadaraSource && source.scoped) {
        for (final extra in doc.querySelectorAll(
          '.wp-biographia-container-around, .code-block, ul[id^=lcp_], a[href*=capitulo-]',
        )) {
          extra.remove();
        }
      }
      final form = source is TurkishSource
          ? source.chapterForm(doc, raw)
          : null;
      final start = source is ArchiveSource ? source.first(doc, url) : null;
      var summary = source.summary == null ? '' : _text(doc, source.summary!);
      if (source is RegionalSource) summary = source.description(doc, summary);
      if (source is ArchiveSource) summary = source.description(doc, summary);
      final cover = detailCover(source, doc, url);
      final info = _metadata(doc, book, source.details, summary);
      final author = switch (source) {
        MadaraSource() => source.author(doc, info.author),
        RegionalSource() => source.author(doc, info.author),
        ArchiveSource() => source.author(doc, info.author),
        _ => info.author,
      };
      final metadata = (
        title: source is ArchiveSource
            ? source.title(doc, info.title)
            : info.title,
        author: author,
        url: info.url,
      );
      return (
        metadata,
        summary,
        start ?? _firstChapterPage(doc, source, url),
        chapterId,
        cover,
        form,
      );
    });

    final chapters = source is TurkishSource && form != null
        ? await _publicArchive(source, form, worker, postArchive)
        : await _collectChapters(
            source,
            url,
            initial,
            chapterId,
            worker: worker,
            load: load,
            post: postChapters,
          );
    if (cover != null) onCover?.call(source, url, cover);
    return (book: metadata, summary: summary, chapters: chapters);
  }

  Future<BookDetails> _structuredDetails(
    StructuredSource source,
    Uri url,
  ) async {
    final raw = await load(source.detailsUrl(url), source: source);
    final info = await worker(() => source.outline(raw, url, _text));
    final entries = {for (final item in info.chapters) item.url: item};
    final pages = info.pages.toList();
    int? totalChapters;
    for (int i = 0; i < pages.length; i++) {
      if (pages.length > 32) {
        throw const SourceFailure(
          'The chapter list exceeds the 32-page limit.',
        );
      }
      final page = pages[i];
      final next = await load(
        sourceUrl(page.toString(), origin: source.base),
        source: source,
      );
      final result = await worker(() => source.nextChapters(next, url, page));
      totalChapters ??= result.total;
      if (result.total != totalChapters) {
        throw const SourceFailure('The chapter count changed. Try again.');
      }
      if (result.next case final following?) {
        if (pages.contains(following)) {
          throw const SourceFailure('Repeated chapter page.');
        }
        pages.add(following);
      }
      final more = result.chapters;
      if (more.isEmpty && result.next != null && source.metadataPage(page)) {
        continue;
      }
      if (more.isEmpty || more.any((item) => entries.containsKey(item.url))) {
        throw const SourceFailure(
          'The requested chapter list changed. Try again.',
        );
      }
      entries.addEntries(more.map((item) => MapEntry(item.url, item)));
      if (entries.length > 10000) {
        throw const SourceFailure('The chapter list exceeds 10,000 entries.');
      }
    }
    if (entries.isEmpty) {
      throw const SourceFailure('No public chapters found.');
    }
    if (totalChapters != null && entries.length != totalChapters) {
      throw const SourceFailure('The chapter list was incomplete.');
    }
    final chapters = entries.values.toList();
    source.sort(chapters);
    if (info.cover case final image?) onCover?.call(source, url, image);
    return (book: info.book, summary: info.summary, chapters: chapters);
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    final url = sourceUrl(chapter.url.toString(), origin: source.base);
    if (source is UserSource) return _userChapter(source, url, load, worker);
    if (source is StructuredSource && !source.isChapter(url)) {
      throw const SourceFailure('Invalid public chapter address.');
    }
    final target = source is StructuredSource ? source.chapterUrl(url) : url;
    final raw = await load(
      sourceUrl(target.toString(), origin: source.base),
      source: source,
    );
    return worker(() {
      if (source is StructuredSource) {
        final text = source.readAt(url, raw, _text);
        if (text.isEmpty) {
          throw const SourceFailure('No public chapter text found.');
        }
        return text;
      }
      final doc = html.parse(raw);
      if (source is RegionalSource && source.name == 'Jaomix') {
        for (final ad in doc.querySelectorAll('div.adblock-service')) {
          ad.remove();
        }
      }
      if (source is PublicSource && source.name == 'RoyalRoad') {
        for (final ad in doc.querySelectorAll('ins')) {
          ad.remove();
        }
      }
      if (source is ArchiveSource) source.prepareChapter(doc);
      var text = _text(doc, source.content);
      if (source is MadaraSource) {
        text = source.chapterText(doc, text);
      }
      if (source is ArchiveSource) {
        text = source.chapterText(text);
        if (text.isEmpty && source.fallbackContent != null) {
          text = source.chapterText(_text(doc, source.fallbackContent!));
        }
      }
      final heading = switch (source) {
        ArchiveSource() => source.heading,
        PublicSource() => source.heading,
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
  final title = rules.title.isEmpty
      ? ''
      : rules is MetaDetails
      ? doc.querySelector(rules.title)?.attributes['content']?.trim() ?? ''
      : doc.querySelector(rules.title)?.text.trim() ?? '';
  var author = rules.author == null
      ? ''
      : rules.author!.contains(':contains(')
      ? userMatches(doc, rules.author!).firstOrNull?.text.trim() ?? ''
      : doc.querySelector(rules.author!)?.text.trim() ?? '';
  if (rules is MetaDetails) {
    author =
        doc.querySelector(rules.author!)?.attributes['content']?.trim() ?? '';
  }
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
    final block =
        node is Element &&
        const {'p', 'div', 'li', 'blockquote'}.contains(node.localName);
    // Some hosts place unwrapped text immediately before a paragraph.
    if (block && result.isNotEmpty) result.writeln();
    for (final child in node.nodes) {
      append(child, depth + 1);
    }
    if (block || node is Element && node.localName == 'br') result.writeln();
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
