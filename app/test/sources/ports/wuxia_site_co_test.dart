import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.wuxiaworldsiteco.en","id":1109443794350718243,"apk":"ireader-en-wuxiaworldsiteco-v2.9.apk","name":"WuxiaWorldSiteco","code":9,"version":"2.9","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  test('WuxiaWorldSiteco confines listing forms and chapter IDs to the installed edition', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final posts = <http.Request>[], calls = <Uri>[];
    var id = '256', redirect = false;
    const card =
        '<div class="item"><a title="Harbor" href="/story/harbor"><img src="/harbor.jpg"></a></div>';
    final httpClient = SourceHttp(
      createClient: () => MockClient((r) async {
        posts.add(r);
        if (redirect) {
          return http.Response('', 307, headers: {'location': '/login'});
        }
        return http.Response(card, 200, headers: {'content-type': 'text/html'});
      }),
    );
    final catalog = HtmlCatalog(
      postListing: httpClient.postListing,
      load: (url, {source}) async {
        calls.add(url);
        return switch (url.path) {
          '/search/Moon%20%26%20sea' => card,
          '/story/harbor' =>
            """
         <h1 class="heading_read">Safe Harbor</h1><div class="content-reading"><p>Jay</p></div>
         <div class="story-introduction-content"><p>Night</p></div>
         <div class="story-introduction__toggler"><span data-id="$id"></span></div>
       """,
          '/get-full-list.ajax' => '<a href="/harbor/1">One</a><a href="//other.test/harbor/3">Ad</a><a href="/harbor/2">Two</a>',
          '/harbor/1' => '<div class="content-story"><p>Heading</p><p>Rain<br>Snow</p><p>Mist</p></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 2)).single;
    expect(
      posts.single.url.toString(),
      'https://wuxiaworldsite.co/ajax-story.ajax',
    );
    expect(posts.single.bodyFields, {
      'count': '6',
      'limit': '6',
      'genres_include': '',
      'keyword': '',
      'order_by': 'real_time',
      'order_type': 'DESC',
      'page': '2',
    });
    expect(
      (await catalog.browseOrdered(site, SourceOrder.popular, 3)).single,
      book,
    );
    expect(posts.last.bodyFields['order_by'], 'views');
    expect((await catalog.browse(site, 'Moon & sea', 1)).single, book);
    final info = await catalog.details(site, book);
    expect(calls.last.query, 'id=256');
    expect(info.book.title, 'Safe Harbor');
    expect(info.book.author, 'Jay');
    expect(info.summary, 'Night');
    expect(info.chapters.map((c) => c.title), ['One', 'Two']);
    expect(
      await catalog.read(site, info.chapters.first),
      'Rain\n\nSnow\n\nMist',
    );
    id = '1&redirect=evil';
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.path, '/story/harbor');
    await expectLater(httpClient.postListing(site, site.search!, 1), failure);
    await expectLater(httpClient.postListing(site, site.browse!, 0), failure);
    expect(posts.length, 2);
    redirect = true;
    await expectLater(catalog.browse(site, '', 1), failure);
    expect(posts.length, 3);
  });
}
