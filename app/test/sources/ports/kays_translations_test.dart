import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.kaystranslations.en","id":6907172317408571137,"apk":"ireader-en-kaystranslations-v2.1.apk","name":"KaysTranslations","code":1,"version":"2.1","description":"English translations and free chapters from Kay","nsfw":false,"lang":"en"}
]''';

void main() {
  test('Kay listing nonce stays in one public request and its newest locked entries stay excluded', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[], posts = <http.Request>[];
    const cards =
        '<article class="kay-card"><div class="kay-card-title"><a href="/series/">Hill</a></div><div class="kay-card-thumb"><img src="/hill.jpg"></div></article>';
    var nonce = 'value123', locked = 1;
    final httpClient = SourceHttp(
      createClient: () => MockClient((req) async {
        posts.add(req);
        final search = req.bodyFields['action'] == 'kay_series_search';
        return http.Response(
          jsonEncode(
            search
                ? [
                    {
                      'url': 'https://kaystls.site/series/',
                      'title': 'Hill',
                      'image': '/hill.jpg',
                    },
                    {'url': '//other.test/series', 'title': 'Other'},
                  ]
                : {'html': cards, 'pagination': ''},
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final client = HtmlCatalog(
      worker: Isolate.run,
      postListing: httpClient.postListing,
      postSearch: httpClient.postSearch,
      load: (url, {source}) async {
        calls.add(url);
        return switch (url.path) {
          '/browse/' =>
            '<main id="kay-browse-grid" data-nonce="$nonce">$cards</main>',
          '/series/' =>
            """
          <div class="entry-content"><div class="wp-block-column">
            <h1>Hill country</h1><p class="wp-block-paragraph">One hill.</p>
            <p class="wp-block-paragraph"><a href="https://novelupdates.com/a">Ignore</a></p>
          </div></div>
          <script id="kay-series-toc-js-js-after">window.KaySeriesTOCData = ${jsonEncode({
              'numLocked': locked,
              'chapters': [
                {'id': 2, 'ts': 50, 'href': '/v2c1', 'title': 'Cloud'},
                {'id': 3, 'ts': 55, 'href': '/v2c2', 'title': 'Paid'},
                {'id': 1, 'ts': 50, 'href': '/v1c1', 'title': 'Sky&nbsp;blue'},
              ],
            })};</script>
        """,
          '/v1c1' => '<div class="entry-content"><div class="wp-block-column"><p class="wp-block-paragraph">Sun</p><p class="wp-block-paragraph">Wind</p></div></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await client.browse(site, '', 1)).single;
    expect(posts, isEmpty);
    expect((await client.browse(site, '', 2)).single, book);
    expect(
      posts.single.url.toString(),
      'https://kaystls.site/wp-admin/admin-ajax.php',
    );
    expect(posts.single.bodyFields, {
      'action': 'kay_browse_query',
      '_wpnonce': 'value123',
      'status': 'all',
      'sort': 'popular',
      'page': '2',
    });
    nonce = 'value456';
    expect(
      (await client.browseOrdered(site, SourceOrder.latest, 1)).single,
      book,
    );
    expect(posts.last.bodyFields['sort'], 'updated_free');
    expect(posts.last.bodyFields['_wpnonce'], nonce);
    expect(encodeSources([site]), isNot(contains(nonce)));
    expect((await client.browse(site, 'Old & new', 1)).single, book);
    expect(posts.last.bodyFields, {
      'action': 'kay_series_search',
      'q': 'Old & new',
    });
    expect(await client.browse(site, 'a', 1), isEmpty);
    expect(await client.browse(site, 'look', 2), isEmpty);
    expect(posts.length, 3);
    final info = await client.details(site, book);
    expect(info.book.title, 'Hill country');
    expect(info.summary, 'One hill.');
    expect(info.chapters.map((c) => c.title), [
      'Volume 1 Sky blue',
      'Volume 2 Cloud',
    ]);
    expect(await client.read(site, info.chapters.first), 'Sun\n\nWind');
    locked = 4;
    await expectLater(client.details(site, book), failure);
    nonce = '';
    await expectLater(client.browse(site, '', 2), failure);
    await expectLater(httpClient.postListing(site, site.browse!, 2), failure);
    expect(posts.length, 3);
  });
}
