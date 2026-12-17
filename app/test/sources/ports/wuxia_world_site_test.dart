import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.wuxiaworldsite.en","id":2450173456282426491,"apk":"ireader-en-wuxiaworldsite-v2.11.apk","name":"WuxiaWorldSite","code":11,"version":"2.11","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  test('WuxiaWorldSite shares book-only chapter forms and refuses off-route posts', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final calls = <Uri>[], posts = <http.Request>[];
    var fallback = false;
    const fragment =
        '<li class="wp-manga-chapter"><a href="/novel/cloud/2">Two</a></li><li class="wp-manga-chapter locked"><a href="/novel/cloud/3">Three</a></li><li class="wp-manga-chapter"><a href="/novel/cloud/1">One</a></li>';
    final httpClient = SourceHttp(
      createClient: () => MockClient((r) async {
        posts.add(r);
        return http.Response(
          fallback && r.url.path.endsWith('ajax/chapters/') ? '' : fragment,
          200,
          headers: {'content-type': 'text/html'},
        );
      }),
    );
    final client = HtmlCatalog(
      postChapters: httpClient.postChapters,
      load: (url, {source}) async {
        calls.add(url);
        return switch (url.path) {
          '/novels-list/page/2/' => '<div class="page-item-detail"><h3 class="h5"><a href="/novel/cloud/">Cloud</a></h3></div>',
          '/' => '<div class="c-tabs-item__content"><div class="post-title"><h3 class="h4"><a href="/novel/cloud/">Cloud</a></h3></div></div>',
          '/novel/cloud/' =>
            """
         <div class="post-title"><h1>Cloudy</h1></div>
         <div class="author-content"><a title="Author"></a></div>
         <div class="description-summary"><div class="summary__content"><p>A story</p></div></div>
       """,
          '/novel/cloud/1' => '<div class="read-container"><div class="reading-content"><h3>One</h3><p>Mist</p></div></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final first = (await client.browse(site, '', 2)).single;
    expect(
      (await client.browseOrdered(site, SourceOrder.popular, 2)).single,
      first,
    );
    expect(calls.last.query, 'm_orderby=views');
    expect((await client.browse(site, 'A & B', 1)).single, first);
    expect(calls.last.queryParameters['s'], 'A & B');
    final info = await client.details(site, first);
    expect(info.book.title, 'Cloudy');
    expect(info.book.author, 'Author');
    expect(info.summary, 'A story');
    expect(info.chapters.map((c) => c.title), ['One', 'Two']);
    expect(await client.read(site, info.chapters.first), 'One\n\nMist');
    expect(posts.single.url.path, '/novel/cloud/ajax/chapters/');
    expect(posts.single.body, isEmpty);
    fallback = true;
    expect((await client.details(site, first)).chapters, info.chapters);
    expect(posts.last.url.path, '/novel/cloud/');
    for (final path in [
      '/admin/sign-out/',
      '//another.test',
      '/novel/cloud/ajax/',
      '/novel/%2f/',
      '/novel/cloud/?delete=true',
    ]) {
      await expectLater(
        httpClient.postChapters(site, path, alternate: true),
        throwsA(isA<SourceFailure>()),
      );
    }
    expect(posts.length, 3);
  });
}
