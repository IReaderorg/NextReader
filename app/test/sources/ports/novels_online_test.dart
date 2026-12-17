import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novelsonline.en","id":3828938891924570401,"apk":"ireader-en-novelsonline-v2.1.apk","name":"NovelsOnline","code":1,"version":"2.1","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  final failure = throwsA(isA<SourceFailure>());
  test('NovelsOnline keeps /top-novel and its public title form distinct', () async {
    final site = decodeSources(catalogIndex).sources.single;
    expect(site.base.origin, 'https://novelsonline.org');
    const card =
        '<div class="top-novel-block"><h2><a href="/sky">Sky</a></h2><div class="top-novel-cover"><img src="/one"></div></div>';
    final posts = <http.Request>[], covers = <Uri>[];
    var redirect = false;
    final httpClient = SourceHttp(
      createClient: () => MockClient((req) async {
        posts.add(req);
        if (redirect) {
          return http.Response('', 302, headers: {'location': '/login'});
        }
        return http.Response(card, 200, headers: {'content-type': 'text/html'});
      }),
    );
    final catalog = HtmlCatalog(
      onCover: (source, book, image) => covers.add(image),
      postSearch: httpClient.postSearch,
      load: (url, {source}) async => switch (url.path) {
        '/top-novel/2' => card,
        '/sky' =>
          """
         <h1>Sky over islands</h1><div class="novel-cover"><a><img src="/two"></a></div>
         <div class="novel-detail-item"><h6>Author(s)</h6><ul class="novel-detail-body"><li>A</li><li>B</li></ul></div>
         <div class="novel-detail-item"><h6>Artist(s)</h6><ul class="novel-detail-body"><li>C</li></ul></div>
         <div class="novel-detail-item"><h6>Description</h6><div class="novel-detail-body">A story.</div></div>
         <ul class="chapter-chs"><li><a href="/sky/1">One</a></li><li><a href="//foreign.test/read">Ad</a></li><li><a href="/sky/2">Two</a></li></ul>
       """,
        '/sky/1' => '<div id="contentall">Blue<br>Green<p>Red<script>bad()</script></p></div>',
        _ => fail('Unexpected request $url'),
      },
    );
    final book = (await catalog.browse(site, '', 2)).single;
    expect((await catalog.browse(site, ' Sea & air ', 1)).single, book);
    expect(posts.single.method, 'POST');
    expect(
      posts.single.url.toString(),
      'https://novelsonline.org/detailed-search',
    );
    expect(posts.single.bodyFields, {'keyword': 'Sea & air', 'search': '1'});
    final info = await catalog.details(site, book);
    expect(info.book.title, 'Sky over islands');
    expect(info.book.author, 'A, B');
    expect(info.summary, 'A story.');
    expect(info.chapters.map((c) => c.title), ['One', 'Two']);
    expect(
      await catalog.read(site, info.chapters.first),
      'Blue\n\nGreen\n\nRed',
    );
    expect(covers.map((c) => c.path), ['/one', '/one', '/two']);
    redirect = true;
    await expectLater(catalog.browse(site, 'Sea', 1), failure);
    expect(posts.length, 2);
    await expectLater(httpClient.postSearch(site, 'a' * 513), failure);
    expect(posts.length, 2);
  });
}
