import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.ranobes.en","id":7992304614005451099,"apk":"ireader-en-ranobes-v2.12.apk","name":"Ranobes","code":12,"version":"2.12","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.ranobes.ru","id":2142278276308964093,"apk":"ireader-ru-ranobes-v2.3.apk","name":"Ranobes","code":3,"version":"2.3","description":"Ranobes - Russian ranobe/novel site","nsfw":false,"lang":"ru"}
]''';

void main() {
  final sites = decodeSources(catalogIndex).sources;
  final failure = throwsA(isA<SourceFailure>());
  test(
    'Ranobes language IDs bind two different origins and independent routes',
    () {
      expect(sites.map((s) => s.base.origin), [
        'https://ranobes.top',
        'https://ranobes.com',
      ]);
      expect(sites.first.id, isNot(sites.last.id));
      expect(sites.map((s) => s.language), ['en', 'ru']);
    },
  );

  test('English Ranobes requests numbered pages, reads inert data and keeps the chapter order', () async {
    final site = sites.first;
    const item =
        '<a href="/other">Skip</a><h2 class="title"><a href="/novels/28-cold.html">Cold</a></h2><div class="fit-cover"><img src="/ice.jpg"></div>';
    final calls = <Uri>[], covers = <Uri>[];
    var lastPage = 2, bookId = 28, chapterId = 1;
    var htmlOnly = false;
    final catalog = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, c) => covers.add(c),
      load: (url, {source}) async {
        calls.add(url);
        final n = url.path == '/chapters/28/page/1/' ? 2 : chapterId;
        return switch (url.path) {
          '/novels/page/2/' => '<div class="short-cont">$item</div>',
          '/ranking/cstart=3&ajax=true' =>
            '<div class="rank-story">$item</div>',
          '/index.php' => '<div class="shortstory">$item</div>',
          '/novels/28-cold.html' =>
            """
         <h1 class="title">Cold air<span>Share</span></h1>
         <div class="tag_list"><a>Jane</a></div>
         <div class="cont-in"><div class="showcont-h"><div class="moreless__full">Winter</div></div></div>
         <div class="r-fullstory-poster"><a href="/cold.jpg"></a></div>
       """,
          '/chapters/28/page/1/' || '/chapters/28/page/2/' =>
            htmlOnly
                ? '<div id="dle-content"><a href="//another.test/read-5.html"><h6>Other</h6></a><a href="/read-4.html"><h6>New</h6></a></div>'
                : '<script>window.__DATA__ = ${jsonEncode({
                    'book_id': bookId,
                    'pages_count': lastPage,
                    'chapters': [
                      {'id': '$n', 'title': 'Part $n'},
                    ],
                  })};</script>',
          '/read-1.html' => '<div id="dle-content"><p>Outside</p><div class="shortstory"><h1>Heading</h1><p>Snow</p></div></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 2)).single;
    expect(book.title, 'Cold');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.popular, 3)).single,
      book,
    );
    expect((await catalog.browse(site, 'Ice & snow', 4)).single, book);
    expect(calls.last.queryParameters['search_start'], '3');
    expect(calls.last.queryParameters['story'], 'Ice & snow');
    final info = await catalog.details(site, book);
    expect(info.book.title, 'Cold air');
    expect(info.book.author, 'Jane');
    expect(info.summary, 'Winter');
    expect(covers.map((u) => u.path), [
      '/ice.jpg',
      '/ice.jpg',
      '/ice.jpg',
      '/cold.jpg',
    ]);
    expect(info.chapters.map((c) => c.title), ['Part 1', 'Part 2']);
    expect(await catalog.read(site, info.chapters.first), 'Heading\n\nSnow');
    chapterId = 2;
    await expectLater(catalog.details(site, book), failure);
    lastPage = 33;
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.path, '/chapters/28/page/1/');
    lastPage = 1;
    bookId = 29;
    await expectLater(catalog.details(site, book), failure);
    htmlOnly = true;
    expect((await catalog.details(site, book)).chapters.single.title, 'New');
  });

  test('Russian Ranobes keeps static public paths separate and drops navigation links', () async {
    final site = sites.last;
    final calls = <Uri>[];
    final catalog = HtmlCatalog(
      load: (url, {source}) async {
        calls.add(url);
        return switch (url.path) {
          '/ranobe/' || '/ranobe/page/2/' || '/index.php' => '<a href="/ranobe/page/1/">Next</a><a href="/ranobe/62-snow.html" title="Снег"><img src="/snow.jpg"></a>',
          '/ranobe/62-snow.html' =>
            """
         <h1>Снег</h1><div class="author">Анна</div><div class="description">Зима</div>
         <a href="/chapters/snow/1.html">Начать чтение</a><a href="/chapters/snow/1.html">Оглавление</a>
         <a href="/chapters/snow/1.html">One</a><a href="/chapters/snow/2.html">Two</a>
         <a href="/chapters/snow/">Ads</a>
       """,
          '/chapters/snow/1.html' =>
            '<div class="chapter-content"><p>Белый</p><p>снег</p></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect((await catalog.browse(site, '', 2)).single, book);
    expect((await catalog.browse(site, 'Снег', 1)).single, book);
    expect(calls.last.queryParameters['story'], 'Снег');
    expect(calls.last.queryParameters['full_search'], '1');
    final info = await catalog.details(site, book);
    expect(info.book.author, 'Анна');
    expect(info.summary, 'Зима');
    expect(info.chapters.map((c) => c.title), ['One', 'Two']);
    expect(await catalog.read(site, info.chapters.first), 'Белый\n\nснег');
  });
}
