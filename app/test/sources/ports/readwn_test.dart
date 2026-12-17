import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.fanmtl.en","id":8296136693518469991,"apk":"ireader-en-fanmtl-v2.3.apk","name":"FanMTL","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.ltnovel.en","id":9215118415900410639,"apk":"ireader-en-ltnovel-v2.3.apk","name":"Ltnovel","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.novelmt.en","id":8917153280498398435,"apk":"ireader-en-novelmt-v2.3.apk","name":"Novelmt","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.readwn.en","id":360679230228192343,"apk":"ireader-en-readwn-v2.3.apk","name":"Readwn","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.wuxiabox.en","id":476516676913011994,"apk":"ireader-en-wuxiabox-v2.2.apk","name":"Wuxiabox","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.wuxiafox.en","id":9058184096799034760,"apk":"ireader-en-wuxiafox-v2.2.apk","name":"Wuxiafox","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.wuxiaspot.en","id":2105100932086724288,"apk":"ireader-en-wuxiaspot-v2.2.apk","name":"WuxiaSpot","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.wuxiav.en","id":496739870442277884,"apk":"ireader-en-wuxiav-v2.2.apk","name":"WuxiaV","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"}
]''';

const books =
    '<li class="novel-item"><a href="/novel/library.html"><h4>Library</h4><div class="novel-cover"><img data-src="/a.jpg"></div></a></li>';
const detail =
    '<h1 class="novel-title">The Library</h1><span itemprop="author">Robin</span><div class="summary">A tale.</div><div class="header-stats"><span><strong>3</strong></span></div>';
const chapter =
    '<div class="titles"><h2>Opening</h2></div><div class="chapter-content">Rose<br>Fox<script>ignored</script></div>';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  test(
    'ReadWN maps the eight published IDs, preserving origins after reinstall',
    () {
      expect(sources, hasLength(8));
      final duplicate = decodeSources(
        catalogIndex.replaceFirst('9215118415900410639', '8296136693518469991'),
      );
      expect(duplicate.rejected, 1);
      expect(duplicate.sources, hasLength(7));
      expect(
        decodeSources(encodeSources(sources)).sources.map((s) => s.id),
        sources.map((s) => s.id),
      );
      expect(
        decodeSources(catalogIndex.replaceFirst('8296136693518469991', '63'))
            .sources,
        hasLength(7),
      );
    },
  );
  for (final source in sources) {
    test(
      '${source.name} follows a same-origin search redirect with GET and uses the exact chapter count',
      () async {
        final requests = <http.Request>[];
        final covers = <Uri>[];
        final httpClient = SourceHttp(
          createClient: () => MockClient((request) async {
            requests.add(request);
            expect(request.url.origin, source.base.origin);
            if (request.method == 'POST') {
              expect(request.url.path, '/e/search/index.php');
              expect(request.bodyFields, {
                'show': 'title',
                'tbname': 'news',
                'tempid': '1',
                'keyboard': '日 & night',
              });
              expect(
                request.headers['referer'],
                '${source.base.origin}/search.html',
              );
              expect(request.headers['origin'], source.base.origin);
              return http.Response('', 302, headers: {'location': '/results'});
            }
            expect(request.method, 'GET');
            expect(request.body, isEmpty);
            return http.Response(switch (request.url.path) {
              '/list/all/all-onclick-2.html' || '/results' => books,
              '/novel/library.html' => detail,
              '/novel/library_1.html' => chapter,
              _ => fail('unexpected URL'),
            }, 200);
          }),
        );
        final service = HtmlCatalog(
          load: httpClient.get,
          postSearch: httpClient.postSearch,
          onCover: (s, b, i) => covers.add(i),
        );
        final book = (await service.browse(source, '', 2)).single;
        expect(book.title, 'Library');
        expect((await service.browse(source, '日 & night', 1)).single, book);
        expect(covers.first.path, '/a.jpg');
        final info = await service.details(source, book);
        expect(info.book.author, 'Robin');
        expect(info.book.title, 'The Library');
        expect(info.summary, 'A tale.');
        expect(info.chapters.map((c) => c.title), [
          'Chapter 1',
          'Chapter 2',
          'Chapter 3',
        ]);
        expect(
          await service.read(source, info.chapters.first),
          'Opening\n\nRose\n\nFox',
        );
        expect(requests, hasLength(5));
      },
    );
  }
  test(
    'bounded chapter counts and restricted form redirects fail closed',
    () async {
      final source = sources.first;
      final failSource = throwsA(isA<SourceFailure>());
      for (final count in ['-1', '0', '10001', '3a']) {
        final service = HtmlCatalog(
          load: (u, {source}) async => detail.replaceFirst('>3<', '>$count<'),
        );
        await expectLater(
          service.details(source, (
            title: 'A',
            author: '',
            url: source.base.resolve('/a.html'),
          )),
          failSource,
        );
      }
      var requests = 0;
      for (final (code, location) in [
        (302, 'https://other.org/'),
        (303, 'http://${source.base.host}/'),
        (307, '/unsafe'),
      ]) {
        final transport = SourceHttp(
          createClient: () => MockClient((req) async {
            requests++;
            return http.Response('', code, headers: {'location': location});
          }),
        );
        await expectLater(transport.postSearch(source, 'title'), failSource);
        await expectLater(transport.postSearch(source, 'x' * 3000), failSource);
      }
      expect(requests, 3);
    },
  );
}
