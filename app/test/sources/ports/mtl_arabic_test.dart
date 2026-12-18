import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.mtlarabic.ar","id":773701570674721233,"apk":"ireader-ar-mtlarabic-v2.3.apk","name":"MtlArabic","code":3,"version":"2.3","description":"مكتبة الخيال - روايات عربية مترجمة","nsfw":false,"lang":"ar"}
]''';

void main() {
  test('MtlArabic joins ranked search results to its public catalogue, then orders chapters', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final calls = <Uri>[], covers = <Uri>[];
    var changed = false, restricted = false;
    final card = {
      'id': 71,
      'slug': 'بحر-١',
      'name': 'بحر',
      'status': 'مكتملة',
      'image': 'sea.png',
      'views': 1,
      'lastUpdate': '2025',
      'description': 'A sea',
    };
    final catalog = [
      card,
      for (var i = 1; i <= 24; i++)
        {
          'id': i,
          'slug': 'book-$i',
          'name': 'Book $i',
          'views': i + 1,
          'lastUpdate': '2024',
        },
      {...card, 'slug': '../invalid', 'views': 500},
      {...card, 'slug': 'account', 'id': 77, 'views': 1000, 'locked': true},
    ];
    final client = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, c) => covers.add(c),
      load: (url, {source}) async {
        calls.add(url);
        expect(url.host, 'mtlarabic.com');
        if (url.pathSegments.first == 'بحر-١') {
          if (url.pathSegments.length == 1) {
            return '<script id="__NOVEL__">${jsonEncode(card)}</script>';
          }
          return '<h1 class="reader-chapter-title">Last</h1><section id="chapterText"><p>A</p><p>B</p></section>';
        }
        return switch (url.path) {
          '/api/novels' => jsonEncode(catalog),
          '/api/search' => jsonEncode([
            {'id': 71},
            {'id': 77},
            {'id': 3},
            {'id': 71},
            {'id': -1},
          ]),
          '/api/novels/71/chapters' => jsonEncode({
            'chapters': url.queryParameters['page'] == '1'
                ? [
                    {'number': 2, 'title': 'Last', 'locked': restricted},
                  ]
                : [
                    {'number': changed ? 2 : 1},
                  ],
            'pagination': {'totalPages': 2, 'totalChapters': 2},
          }),
          _ => fail('Unexpected request $url'),
        };
      },
    );
    expect(site.orders, [
      SourceOrder.popular,
      SourceOrder.completed,
      SourceOrder.latest,
    ]);
    expect(site.browse!.paginated, isTrue);
    final popular = await client.browse(site, '', 1);
    expect(popular.length, 24);
    expect(popular.first.title, 'Book 24');
    final book = (await client.browse(site, '', 2)).single;
    expect(book.title, 'بحر');
    expect(covers.last.path, '/images/novels/sea.png');
    expect(
      (await client.browseOrdered(site, SourceOrder.latest, 1)).first,
      book,
    );
    expect(
      (await client.browseOrdered(site, SourceOrder.completed, 1)).single,
      book,
    );
    final search = await client.browse(site, 'foo  bar', 1);
    expect(search.map((b) => b.title), ['بحر', 'Book 3']);
    expect(calls[calls.length - 2].query, 'q=foo%2Bbar');
    final details = await client.details(site, book);
    expect(calls.last.query, 'page=2&limit=500');
    expect(details.summary, 'A sea');
    expect(details.chapters.map((c) => c.title), ['الفصل 1', 'الفصل 2: Last']);
    expect(await client.read(site, details.chapters.last), 'Last\n\nA\n\nB');
    final failure = throwsA(isA<SourceFailure>());
    changed = true;
    await expectLater(client.details(site, book), failure);
    changed = false;
    restricted = true;
    await expectLater(client.details(site, book), failure);
    final before = calls.length;
    await expectLater(
      client.read(site, (url: site.base.resolve('/api/chapters/7'), title: '')),
      failure,
    );
    expect(calls.length, before);
  });
  test(
    'MtlArabic marks approved public API requests afresh after redirects',
    () async {
      final site = decodeSources(catalogIndex).sources.single;
      final seen = <String?>[];
      final client = SourceHttp(
        createClient: () => MockClient((request) async {
          seen.add(request.headers['x-app-request']);
          expect(request.headers['authorization'], isNull);
          expect(request.headers['cookie'], isNull);
          return switch (request.url.path) {
            '/api/novels' => http.Response(
              '',
              302,
              headers: {'location': '/public'},
            ),
            '/api/search' => http.Response(
              '',
              302,
              headers: {'location': 'https://other.example/api/novels'},
            ),
            _ => http.Response('', 200),
          };
        }),
      );
      for (final path in [
        '/api/novels',
        '/api/novels/21/chapters',
        '/api/account',
        '/api/novels/../private',
      ]) {
        await client.get(site.base.resolve(path), source: site);
      }
      await expectLater(
        client.get(site.base.resolve('/api/search?q=page'), source: site),
        throwsA(isA<SourceFailure>()),
      );
      expect(seen, ['true', null, 'true', null, null, 'true']);
    },
  );
}
