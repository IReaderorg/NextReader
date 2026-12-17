import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.fenrir.en","id":1971001510155696709,"apk":"ireader-en-fenrir-v2.11.apk","name":"Fenrir","code":11,"version":"2.11","description":"Read novels from Fenrir Realm","nsfw":false,"lang":"en"},
{"pkg":"ireader.fenrirrealm.en","id":5570959485715163161,"apk":"ireader-en-fenrirrealm-v2.1.apk","name":"FenrirRealm","code":1,"version":"2.1","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  final failure = throwsA(isA<SourceFailure>());
  test('two distinct publisher identities share the Fenrir Realm host', () {
    expect(sources.map((s) => s.name), ['Fenrir', 'FenrirRealm']);
    expect(sources.map((s) => s.id).toSet(), hasLength(2));
    expect(sources.map((s) => s.base).toSet().single.host, 'fenrirealm.com');
  });
  for (final site in sources) {
    test(
      '${site.name} reads free grouped chapters and rejects changed or malformed delivery',
      () async {
        final requests = <Uri>[], covers = <Uri>[];
        var mode = 'ok';
        final catalog = HtmlCatalog(
          onCover: (s, b, i) => covers.add(i),
          load: (url, {source}) async {
            requests.add(url);
            expect(url.origin, site.base.origin);
            if (url.path == '/api/series/filter') {
              return jsonEncode({
                'data': [
                  {
                    'slug': 'blue',
                    'title': 'Blue',
                    'cover': 'storage/blue.jpg',
                  },
                  {'slug': '../other', 'title': 'Foreign'},
                  {'slug': 'blue', 'title': 'Blue'},
                ],
              });
            }
            if (url.path == '/series/blue') {
              return '''<h1 class="my-2">Blue</h1><div class="flex-1"><div class="mb-3"><a class="inline-flex">Jo</a></div></div>
             <div class="overflow-hidden transition-all"><p>Water</p></div>''';
            }
            if (url.path == '/api/novels/chapter-list/blue') {
              if (mode == 'invalid') return '{}';
              if (mode == 'locked') {
                return '[{"number":2,"locked":{"price":30}}]';
              }
              return jsonEncode([
                {
                  'number': 2,
                  'group': {'index': 1, 'slug': 'first'},
                  'title': 'Chapter 2 - High',
                },
                {'number': 1, 'title': 'Low'},
                {
                  'number': 3,
                  'locked': {'price': 10},
                },
                {
                  'number': 4,
                  'group': {'index': 2, 'slug': '../no'},
                },
              ]);
            }
            if (url.path == '/series/blue/chapter-1') {
              return '<div id="reader-area-1"><p>Wind</p><div class="ads"><p>Ad</p></div><p>Water</p></div>';
            }
            return fail('Unexpected path');
          },
        );
        final found = (await catalog.browse(site, '', 1)).single;
        expect(requests.last.queryParameters, {
          'page': '1',
          'per_page': '20',
          'status': 'any',
          'order': 'popular',
        });
        expect(
          (await catalog.browseOrdered(site, SourceOrder.latest, 2)).single,
          found,
        );
        expect(requests.last.queryParameters['order'], 'latest');
        expect((await catalog.browse(site, 'Wind & water', 1)).single, found);
        expect(requests.last.queryParameters['search'], 'Wind & water');
        expect(
          requests.last.queryParameters.containsKey('order'),
          site.name == 'FenrirRealm',
        );
        final detail = await catalog.details(site, found);
        expect(detail.book.author, 'Jo');
        expect(detail.summary, 'Water');
        expect(covers.first.path, '/storage/blue.jpg');
        expect(detail.chapters.map((c) => c.title), [
          'Chapter 1 - Low',
          'Vol 1 Chapter 2 - High',
        ]);
        expect(detail.chapters.last.url.path, '/series/blue/first/chapter-2');
        expect(
          await catalog.read(site, detail.chapters.first),
          'Wind\n\nWater',
        );
        for (final error in ['invalid', 'locked']) {
          mode = error;
          await expectLater(catalog.details(site, found), failure);
        }
      },
    );
  }
}
