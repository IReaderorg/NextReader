import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.galaxynovels.ar","id":764266148474396018,"apk":"ireader-ar-galaxynovels-v2.11.apk","name":"GalaxyNovels","code":11,"version":"2.11","description":"مجرة الروايات - قراءة الروايات المترجمة بجودة عالية","nsfw":false,"lang":"ar"}
]''';

void main() {
  test('GalaxyNovels resolves public chapter lists on the same book and rejects unreviewed indices', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final calls = <Uri>[], covers = <Uri>[];
    const cache = '/wp-content/uploads/wor-reader-cache/search/';
    const path = '/novel/rain/';
    var id = '12', index = '${cache}v1.json', chapter = '${path}chapter-1/نور/';
    final client = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, c) => covers.add(c),
      load: (url, {source}) async {
        calls.add(url);
        expect(url.host, 'galaxynovels.com');
        return switch (url.path) {
          '/novels/' || '/novels/page/2/' || '/recent/' =>
            '<article class="wor-novel-card"><h3><a href="$path">Rain</a></h3><img class="wor-cover-img" data-src="/c.png"></article>',
          '/' =>
            '<article class="wor-novel-card"><h3><a href="/novel/not-latest/">Other</a></h3></article><article class="wor-latest-item"><h3><a href="$path">Rain</a></h3></article>',
          '/library/' =>
            '<article class="wor-library-card"><h2 class="wor-library-card__title"><a href="$path">Rain</a></h2></article>',
          path =>
            '<h1 data-novel-id="$id">Rain</h1><div class="wor-single-hero__meta-text"><span>Ali</span></div><div class="wor-single-summary__text">Clouds</div>',
          '${cache}manifest.json' => jsonEncode({'index': index}),
          '${cache}v1.json' => jsonEncode({
            'items': [
              {'u': path, 'id': 12},
            ],
          }),
          '/wp-json/wor-reader/v1/offline/novels/12' => jsonEncode({
            'chapters': [
              {
                'url': '${path}chapter-2/',
                'position': 2,
                'title': 'End',
                'access': 'public',
              },
              {'url': '${path}chapter-3/', 'access': 'login'},
              {'url': '${path}chapter-4/', 'access': 'public', 'paid': true},
              {
                'url': chapter,
                'order': '1.0',
                'label': 'One',
                'title': 'Start',
                'access': 'public',
              },
            ],
          }),
          _ when url.pathSegments.contains('نور') => '<div data-public-text><p>Banner</p></div><div class="wor-reader-text-surface"><p>يرجى تفعيل JavaScript</p><p>Lights</p></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final found = (await client.browse(site, '', 1)).single;
    expect(calls.single.query, 'sort=popular&period=month');
    expect(covers.single.path, '/c.png');
    expect((await client.browse(site, '', 2)).single, found);
    expect(
      (await client.browseOrdered(site, SourceOrder.latest, 1)).single,
      found,
    );
    expect(
      (await client.browseOrdered(site, SourceOrder.newest, 2)).single,
      found,
    );
    expect(calls.last.query, 'recent_page=2');
    expect((await client.browse(site, 'a b', 1)).single, found);
    expect(calls.last.queryParameters, {'q': 'a b'});
    final details = await client.details(site, found);
    expect(details.book.author, 'Ali');
    expect(details.summary, 'Clouds');
    expect(details.chapters.map((c) => c.title), ['One : Start', 'End']);
    expect(await client.read(site, details.chapters.first), 'Lights');
    id = '';
    expect((await client.details(site, found)).chapters, details.chapters);
    final failure = throwsA(isA<SourceFailure>());
    for (final blocked in [
      'https://other.example/${cache}v1.json',
      '/private/admin.json',
      '${cache}v1.json?admin=1',
    ]) {
      index = blocked;
      await expectLater(client.details(site, found), failure);
      expect(calls.last.path, '${cache}manifest.json');
    }
    id = '12';
    chapter = '/novel/other/chapter-1/';
    await expectLater(client.details(site, found), failure);
  });
}
