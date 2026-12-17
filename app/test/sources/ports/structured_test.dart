import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.brightnovels.en","id":5063535590230494450,"apk":"ireader-en-brightnovels-v2.1.apk","name":"BrightNovels","code":1,"version":"2.1","description":"English translations from Bright Novels","nsfw":false,"lang":"en"},
{"pkg":"ireader.wattpad.en","id":4553407678232489809,"apk":"ireader-en-wattpad-v2.1.apk","name":"Wattpad","code":1,"version":"2.1","description":"Browse free public stories and read their chapters on Wattpad","nsfw":false,"lang":"en"},
{"pkg":"ireader.wuxiaclick.en","id":8205328871368913707,"apk":"ireader-en-wuxiaclick-v2.2.apk","name":"WuxiaClick","code":2,"version":"2.2","description":"Read Wuxia, Light and Korean Novels at WuxiaClick","nsfw":false,"lang":"en"}
]''';

String dataPage(Map<String, Object> props) {
  final data = const HtmlEscape().convert(jsonEncode({'props': props}));
  return '<div id="app" data-page="$data"></div>';
}

String pageProps(Map<String, Object> props) {
  final data = jsonEncode({
    'props': {'pageProps': props},
  });
  return '<script type="application/json" id="__NEXT_DATA__">$data</script><script>forbidden()</script>';
}

void main() {
  final sources = decodeSources(catalogIndex).sources;
  Source edition(String name) => sources.singleWhere((s) => s.name == name);
  final failure = throwsA(isA<SourceFailure>());

  test('data-driven editions survive verified storage and reject malformed responses', () async {
    expect(sources.map((s) => s.name), [
      'BrightNovels',
      'Wattpad',
      'WuxiaClick',
    ]);
    final restored = decodeSources(encodeSources(sources)).sources;
    for (final source in restored) {
      final catalog = HtmlCatalog(
        load: (uri, {source}) async =>
            '<script>location.href="/redirect"</script>',
      );
      await expectLater(catalog.browse(source, '', 1), failure);
      await expectLater(
        catalog.details(source, (
          title: 'Novel',
          author: '',
          url: source.base.resolve('/other/1'),
        )),
        failure,
      );
    }
  });

  test('BrightNovels decodes inert props and excludes premium or unlocked-false chapters', () async {
    final site = edition('BrightNovels');
    final requests = <Uri>[], images = <Uri>[];
    var unlocked = true;
    const book = {
      'title': 'Three days',
      'slug': 'three-days',
      'chapters_count': 4,
      'description': '<p>On shore</p>',
      'cover': {'url': '/photo.png'},
    };
    final catalog = HtmlCatalog(
      worker: <T>(T Function() task) => Isolate.run(task),
      onCover: (s, b, i) => images.add(i),
      load: (url, {source}) async {
        expect(url.origin, site.base.origin);
        requests.add(url);
        return switch (url.path) {
          '/series' => dataPage({
            'seriesList': {
              'data': [
                book,
                {...book, 'slug': '../outside'},
                {...book, 'chapters_count': 0},
                book,
              ],
            },
          }),
          '/series/three-days' => dataPage({'series': book}),
          '/series/three-days/chapters/free' => jsonEncode({
            'chapters': [
              {'is_premium': true, 'name': 'Paid', 'slug': 'pay'},
              {'slug': 'part-2', 'title': 'Second'},
              {'slug': '../other', 'title': 'Wrong'},
              {'slug': 'part-1', 'name': 'First'},
            ],
          }),
          '/series/three-days/part-1' => dataPage({
            'isUnlocked': unlocked,
            'chapter': {
              'content': '<h2>First</h2><p>Water<script>no</script></p>',
            },
          }),
          _ => fail('unexpected route'),
        };
      },
    );
    final found = (await catalog.browse(site, '', 1)).single;
    expect(found.title, 'Three days');
    expect(requests.last.queryParameters, {'page': '1'});
    expect((await catalog.browse(site, '河 & sea', 2)).single, found);
    expect(requests.last.queryParameters, {'page': '2', 'search': '河 & sea'});
    final info = await catalog.details(site, found);
    expect(info.summary, 'On shore');
    expect(images.last.path, '/photo.png');
    expect(info.chapters.map((c) => c.title), ['First', 'Second']);
    expect(await catalog.read(site, info.chapters.first), 'First\n\nWater');
    unlocked = false;
    await expectLater(catalog.read(site, info.chapters.first), failure);
  });

  test('Wattpad honors public-only rows, stable IDs, direct links and pagination', () async {
    final site = edition('Wattpad');
    final requests = <Uri>[];
    final base = site.base.origin;
    final book = {
      'id': 123,
      'title': 'Cloud',
      'url': '$base/story/123-cloud',
      'user': {'name': 'Robin'},
      'description': 'Rain',
      'cover': 'https://images.other.org/c.jpg',
    };
    var locked = false;
    final catalog = HtmlCatalog(
      onCover: (s, b, i) => fail('foreign image'),
      load: (url, {source}) async {
        requests.add(url);
        if (url.path == '/v4/stories') {
          return jsonEncode({
            'stories': [
              book,
              {...book, 'id': 124, 'mature': true},
              {...book, 'id': 125, 'paidModel': 'paid'},
              book,
            ],
          });
        }
        if (url.path == '/api/v3/stories/123') {
          return jsonEncode({
            ...book,
            'locked': locked,
            'parts': [
              {'id': 401, 'title': 'Open', 'url': '$base/401-open'},
              {'id': 402, 'url': '$base/402-locked', 'isLocked': true},
              {'id': 403, 'url': '$base/403-paid', 'paid': true},
              {'id': 404, 'url': '$base/405-mismatch'},
              {'id': 406, 'url': 'https://other.org/406'},
            ],
          });
        }
        if (url.path == '/401-open') {
          return '<article class="story-part"><div class="part-content"><div class="panel-reading"><p>navigation</p><p data-p-id="1">Clear</p></div></div></article>';
        }
        return fail('unexpected request');
      },
    );
    final found = (await catalog.browse(site, '', 2)).single;
    expect(found.author, 'Robin');
    expect(requests.last.queryParameters['offset'], '20');
    expect(requests.last.queryParameters['limit'], '20');
    expect((await catalog.browse(site, 'A & B', 1)).single, found);
    expect(requests.last.queryParameters['query'], 'A & B');
    final info = await catalog.details(site, found);
    expect(info.chapters.single.title, 'Open');
    expect(await catalog.read(site, info.chapters.single), 'Clear');
    locked = true;
    await expectLater(catalog.details(site, found), failure);
    await expectLater(
      catalog.read(site, (
        title: 'Wrong',
        url: site.base.resolve('/api/v3/stories/123'),
      )),
      failure,
    );
    expect(requests, hasLength(5));
  });

  test('WuxiaClick reads inert page data, bounds ranges and sorts independent chapter pages', () async {
    final site = edition('WuxiaClick');
    const book = {
      'title': 'Evergreen',
      'slug': 'evergreen',
      'author': {'name': 'Mai'},
      'description': 'The forest',
    };
    final requests = <Uri>[];
    var excessive = false;
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        final n = uri.queryParameters['page'] == '1' ? 1 : 2;
        if (uri.path == '/novel/evergreen') {
          return pageProps({
            'novel': book,
            'toc': {
              'range': {'page': n},
              'ranges': excessive
                  ? List.generate(33, (i) => {'page': i + 1})
                  : [
                      {'page': 2},
                      {'page': 1},
                      {'page': 1},
                    ],
              'items': [
                {'number': n, 'title': 'Book $n'},
              ],
            },
          });
        }
        if (uri.path.startsWith('/chapter/')) {
          return pageProps({
            'data': {
              'chapter': {
                'paragraphs': ['Rain', '', 'Wind'],
              },
            },
          });
        }
        return pageProps({
          uri.path == '/browse' ? 'listing' : 'result': {
            'items': [book],
          },
        });
      },
    );
    final found = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.queryParameters['order_by'], 'popular');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.rating, 2)).single,
      found,
    );
    expect(requests.last.queryParameters['order_by'], 'rating');
    expect((await catalog.browse(site, 'Green & wet', 1)).single, found);
    expect(requests.last.pathSegments.last, 'Green & wet');
    final info = await catalog.details(site, found);
    expect(info.book.author, 'Mai');
    expect(info.chapters.map((c) => c.title), ['Book 1', 'Book 2']);
    expect(await catalog.read(site, info.chapters.first), 'Rain\n\nWind');
    excessive = true;
    await expectLater(catalog.details(site, found), failure);
    expect(requests, hasLength(7));
  });

  test('WuxiaClick keeps concurrent cursors independent and rejects switched or repeated pages', () async {
    final site = edition('WuxiaClick');
    var mode = 'normal';
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        final n = uri.hasQuery ? 2 : 1;
        final slug = mode == 'switch' && n == 2
            ? 'wrong'
            : uri.pathSegments.last;
        await Future<void>.delayed(Duration.zero);
        return pageProps({
          'novel': {'title': slug, 'slug': slug},
          'toc': {
            'range': {'page': n},
            'ranges': [
              {'page': 1},
              {'page': 2},
            ],
            'items': [
              {'number': mode == 'repeat' ? 1 : n, 'title': slug},
            ],
          },
        });
      },
    );
    Future<BookDetails> details(String slug) => catalog.details(site, (
      title: slug,
      author: '',
      url: site.base.resolve('/novel/$slug'),
    ));
    final result = await Future.wait([details('a'), details('b')]);
    expect(result.first.chapters.last.url.path, '/chapter/a-2');
    expect(result.last.chapters.last.url.path, '/chapter/b-2');
    for (final invalid in ['switch', 'repeat']) {
      mode = invalid;
      await expectLater(details('a'), failure);
    }
  });
}
