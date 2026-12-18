import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.noveltime.ar","id":5671794839356442001,"apk":"ireader-ar-noveltime-v2.3.apk","name":"NovelTime","code":3,"version":"2.3","description":"نوفل تايم - روايات ويب مترجمة للعربية","nsfw":false,"lang":"ar"}
]''';

void main() {
  test('NovelTime scopes opaque cursors and requests only published public chapters by ID', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final calls = <Uri>[], covers = <Uri>[];
    final card = {
      'slug': 'sun',
      'id': 'abc',
      'title': 'Sun',
      'coverURL': '/cover.png',
      'descriptionLong': 'Heat',
    };
    var invalid = false, locked = false, wrongId = false, redirected = false;
    final client = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, c) => covers.add(c),
      load: (url, {source}) async {
        calls.add(url);
        expect(url.host, 'novltime.com');
        final next = url.queryParameters['cursor'] == null;
        final scope =
            url.queryParameters['sort'] ??
            url.queryParameters['q'] ??
            'chapters';
        final cursor = '$scope+=&q=unsafe';
        if (!next) expect(url.queryParameters['cursor'], cursor);
        final meta = {'hasMore': next || invalid, 'nextCursor': cursor};
        final entries = [
          {...card, 'title': next ? 'Sun' : 'Moon'},
          {...card, 'locked': true},
        ];
        return switch (url.path) {
          '/api/v1/novels' => jsonEncode({'data': entries, 'meta': meta}),
          '/api/v1/search' => jsonEncode({
            'data': {...meta, 'items': entries},
          }),
          '/api/v1/novels/sun' => jsonEncode({'data': card}),
          '/api/v1/novels/abc/chapters/published' => jsonEncode({
            'data': next
                ? [
                    {'id': 'id-1', 'slug': 'one', 'order': 1},
                    {'id': 'id-3', 'slug': 'secret', 'isPaid': true},
                  ]
                : [
                    {'slug': 'two', 'title': 'End'},
                  ],
            'meta': meta,
          }),
          '/api/v1/chapters/id-1' =>
            redirected
                ? '<main><p>Log in</p></main>'
                : jsonEncode({
                    'data': {
                      'id': wrongId ? 'other' : 'id-1',
                      'locked': locked,
                      'contentJson': [
                        {'text': 'One'},
                        {'text': 'Two'},
                      ],
                    },
                  }),
          '/ar/novel/sun/chapter/two' => '<article><p>End</p></article>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    expect(await client.browse(site, 'sky', 2), isEmpty);
    expect(calls, isEmpty);
    final pages = await Future.wait([
      client.browse(site, '', 1),
      client.browse(site, 'sky', 1),
      client.browseOrdered(site, SourceOrder.rating, 1),
    ]);
    final book = pages.first.single;
    expect(book.url.query, 'novelId=abc');
    expect(covers.first.path, '/cover.png');
    expect(calls.first.query, 'limit=30&sort=latest');
    expect(calls[1].query, 'q=sky&limit=30');
    expect((await client.browse(site, 'sky', 2)).single.title, 'Moon');
    expect(
      (await client.browseOrdered(site, SourceOrder.rating, 2)).single.title,
      'Moon',
    );
    expect(await client.browse(site, 'sky', 3), isEmpty);
    expect(
      await client.browse(decodeSources(catalogIndex).sources.single, '', 2),
      isEmpty,
    );
    final failure = throwsA(isA<SourceFailure>());
    invalid = true;
    await expectLater(client.browse(site, '', 2), failure);
    invalid = false;
    final details = await client.details(site, book);
    expect(details.summary, 'Heat');
    expect(details.chapters.map((c) => c.title), ['الفصل 1', 'End']);
    expect(details.chapters.first.url.query, 'chapterId=id-1');
    expect(await client.read(site, details.chapters.first), 'One\n\nTwo');
    expect(await client.read(site, details.chapters.last), 'End');
    locked = true;
    await expectLater(client.read(site, details.chapters.first), failure);
    locked = false;
    wrongId = true;
    await expectLater(client.read(site, details.chapters.first), failure);
    wrongId = false;
    redirected = true;
    await expectLater(client.read(site, details.chapters.first), failure);
    final count = calls.length;
    final unsafe = site.base.resolve(
      '/ar/novel/sun/chapter/one?chapterId=..%2Fother',
    );
    await expectLater(client.read(site, (url: unsafe, title: '')), failure);
    expect(calls.length, count);
    invalid = true;
    await expectLater(client.details(site, book), failure);
  });
}
