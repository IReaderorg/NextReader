import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../../domain/source.dart';
import 'archive.dart';
import 'json.dart';
import 'site.dart';

const _sites = {
  'ireader.arabnovels.ar': PortSite(
    '7557029473695664746',
    'ArabNovels',
    'ar',
    2,
    'arabnovels.com',
  ),
};
const _invalid = SourceFailure(
  'The public ArabNovels reader data has changed.',
);
const _all = CatalogRules(
  '/novels',
  'article.group',
  'h3',
  'a',
  null,
  localSearch: true,
);

/// Read only JSON text chunks from the publisher's server-rendered document.
/// No JavaScript invocation or interpretation of arbitrary expressions.
String _stream(Document doc) {
  final result = StringBuffer();
  var chunks = 0;
  for (final script in doc.querySelectorAll('script')) {
    final text = script.text.trim();
    const prefix = 'self.__next_f.push(';
    if (!text.startsWith('$prefix[1,"')) continue;
    final end = text.endsWith(');') ? 2 : 1;
    if (end == 1 && !text.endsWith(')')) {
      throw _invalid;
    }
    final row = portArray(text.substring(prefix.length, text.length - end));
    if (++chunks > 256 || row.length != 2 || row.last is! String) {
      throw _invalid;
    }
    result.write(row.last);
  }
  return result.toString();
}

final class ArabNovels extends ArchiveSource {
  ArabNovels._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.all: _all,
          SourceOrder.popular: CatalogRules(
            '/novels?sort=popular',
            'article.group',
            'h3',
            'a',
            null,
          ),
        },
        search: _all,
        details: const DetailRules('h1', author: 'a[href^="/u/"]'),
        summary: null,
        listImage: 'img',
        detailImage: 'img[src*="/media/covers/"]',
        chapters: const ChapterRules(
          'a[href*="/read/"]',
          'span',
          'self',
          false,
        ),
        content: '#chapter-body p',
      );

  static ArabNovels? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? ArabNovels._(entry, site)
        : null;
  }

  @override
  Uri? bookLink(Uri? url) =>
      url != null &&
          !url.hasQuery &&
          RegExp(r'^/novels/[^/]+/?$').hasMatch(url.path)
      ? url
      : null;

  @override
  String description(Document doc, String fallback) =>
      doc
          .querySelector('meta[property="og:description"]')
          ?.attributes['content']
          ?.trim() ??
      fallback;

  static final _number = RegExp(r'^[0-9]{1,8}(?:\.[0-9]{1,5})?$');

  RemoteChapter? _chapter(Uri book, Object? raw) {
    final value = raw.toString();
    if (!_number.hasMatch(value)) return null;
    final n = double.parse(value);
    if (n <= 0) return null;
    final number = n == n.toInt() ? n.toInt().toString() : n.toString();
    final path = book.pathSegments[1];
    return (
      url: base.replace(pathSegments: ['read', path, number, '']),
      title: 'الفصل $number',
    );
  }

  @override
  bool replacesInitialLinks(ChapterSlice directory) => directory.total != null;
  @override
  bool requireNewChapters(ChapterSlice directory) => false;

  @override
  ChapterSlice first(Document doc, Uri book) {
    final entries = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      final path = link(a, base)?.pathSegments;
      if (path == null ||
          path.length < 3 ||
          path.first != 'read' ||
          path[1] != book.pathSegments[1] ||
          a.classes.contains('locked') ||
          a.classes.contains('premium')) {
        continue;
      }
      if (_chapter(book, path[2]) case final entry?) {
        entries[entry.url] = entry;
      }
    }
    return (
      chapters: entries.values.toList(),
      next: _chapter(book, 1)!.url,
      total: null,
    );
  }

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final stream = _stream(doc);
    final start = RegExp(r'"index"\s*:\s*\[').firstMatch(stream);
    if (start == null) return (chapters: const [], next: null, total: null);
    final rows = firstPortArray(stream.substring(start.end - 1));
    final chapters = <RemoteChapter>[];
    for (final row in rows.whereType<Map<String, dynamic>>()) {
      if (unavailableRow(row)) continue;
      if (_chapter(book, row['number']) case final entry?) {
        chapters.add(entry);
      }
    }
    return (chapters: chapters, next: null, total: 1);
  }

  @override
  void sortChapters(List<RemoteChapter> entries) {
    double number(RemoteChapter c) => double.parse(c.url.pathSegments[2]);
    entries.sort((a, b) => number(a).compareTo(number(b)));
  }

  @override
  void prepareChapter(Document doc) {
    if (doc.querySelector(content) != null) return;
    final stream = _stream(doc);
    final start = RegExp(r'''(?:"id"\s*:\s*|id=)"chapter-body"''')
        .firstMatch(stream);
    if (start == null) {
      throw _invalid;
    }
    final reference = RegExp(r'"__html"\s*:\s*"\$([0-9a-f]{1,12})"')
        .firstMatch(stream.substring(start.end));
    if (reference == null || reference.start > 2048) {
      throw _invalid;
    }
    final marker = RegExp('(?:^|\\n)${reference.group(1)}:T([0-9a-fA-F]{1,8}),')
        .firstMatch(stream);
    if (marker == null) {
      throw _invalid;
    }
    // React uses the UTF-8 byte count here. UTF-16 string offsets would
    // truncate Arabic text or accidentally include the following record.
    final count = int.parse(marker.group(1)!, radix: 16);
    final bytes = utf8.encode(stream.substring(marker.end));
    if (count <= 0 || count > bytes.length) {
      throw _invalid;
    }
    try {
      final body = html.parseFragment(utf8.decode(bytes.sublist(0, count)));
      final target = Element.tag('div')
        ..id = 'chapter-body'
        ..append(body);
      doc.body?.append(target);
    } on FormatException {
      throw _invalid;
    }
  }
}
