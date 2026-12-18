import 'dart:convert';

import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'compatibility.dart' show example, check;

Future<void> main() async {
  final rules = decodeSources(jsonEncode(example)).sources.single;
  const listing =
      '<article><img src="/result.png"><a href="/title"><div class="name">Result</div></a></article>';
  final pages = {
    '/latest?n=1': '<div class="entry"><a href="/title"><h2>Book</h2></a><img data-src="/latest.jpg"></div>',
    '/find?q=fire&n=1': listing,
    '/title': '<h1>Title</h1><span class="byline">Writer</span><img id="art" src="/book.jpg"><li><a href="/two">Two</a></li><a class="next" href="/toc?p=2">Continue</a>',
    '/toc?p=2': '<li><a href="/one">One</a></li>',
    '/one': '<div id="prose"><p>Text one</p><div class="ad">Ad</div></div><a class="more" href="/one?p=2">Continue</a>',
    '/one?p=2': '<div id="prose">Text two</div>',
  };
  final calls = <String>[];
  final images = <String>[];
  final catalog = HtmlCatalog(
    load: (uri, {source}) async {
      check(uri.origin == rules.base.origin, 'unapproved host');
      final path = uri.toString().substring(uri.origin.length);
      calls.add(path);
      return pages[path] ?? (throw StateError('unexpected request $path'));
    },
    onCover: (source, book, image) => images.add(image.path),
  );
  await catalog.browse(rules, '', 1);
  final book = (await catalog.browse(rules, 'fire', 1)).single;
  final info = await catalog.details(rules, book);
  check(
    images.join(' ') == '/latest.jpg /result.png /book.jpg',
    'listing and detail images $images',
  );
  check(
    info.book.title == 'Title' && info.book.author == 'Writer',
    'detail fields',
  );
  check(
    info.chapters.map((c) => c.title).join(' ') == 'One Two',
    'reverse combined TOC',
  );
  check(
    await catalog.read(rules, info.chapters.first) == 'Text one\n\nText two',
    'clean split content',
  );
  final before = calls.length;
  for (final link in ['https://not-authorized.example.org/one', '/one']) {
    pages['/one'] =
        '<div id="prose">Partial</div><a class="more" href="$link">more</a>';
    try {
      await catalog.read(rules, info.chapters.first);
      throw StateError('partial content accepted');
    } on SourceFailure {
      continue;
    }
  }
  check(
    calls.length == before + 2,
    'no foreign request or repeated page request',
  );
  final onlyAuthor = decodeSources(
    jsonEncode({
      ...example,
      'ruleBookInfo': {'author': '.byline'},
    }),
  ).sources.single;
  final authorInfo = await catalog.details(onlyAuthor, book);
  check(
    authorInfo.book.title == book.title && authorInfo.book.author == 'Writer',
    'title fallback',
  );
}
