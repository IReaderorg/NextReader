import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.freewebnovel.en","id":3970612267773145070,"apk":"ireader-en-freewebnovel-v2.21.apk","name":"FreeWebNovel","code":21,"version":"2.21","description":"","nsfw":false,"lang":"en"}
]''';

const listing =
    '<div class="ul-list1"><div class="li-row"><div class="txt"><a href="/novel/cloud" title="Cloud">C</a></div><div class="pic"><img src="/small.jpg"></div></div></div>';
const detail =
    '<div class="m-desc"><h1 class="tit">Cloud Walk</h1></div><div class="right"><a class="a1" title="April">Writer</a></div><div class="inner"><p>A trip.</p></div>';
const text =
    '<div class="txt"><div id="article"><h4>Arrival</h4><p>Trees</p><p>Fog</p></div></div>';
void main() {
  test('native FreeWebNovel reads paged JSON chapter HTML, preserving order, IDs and filters', () async {
    final source = decodeSources(catalogIndex).sources.single;
    final requests = <Uri>[], covers = <Uri>[];
    final catalog = HtmlCatalog(
      onCover: (s, b, i) => covers.add(i),
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/novel/cloud') {
          if (!uri.hasQuery) return detail;
          final n = uri.queryParameters['page'];
          expect(uri.queryParameters, {
            'ajax': 'chapters',
            'page': n,
            'pageSize': '200',
          });
          return jsonEncode({
            'totalPage': '2',
            'html':
                '<li><a href="/novel/cloud/$n" title="Part $n">Open</a></li><li><a href="//other.org/x">Wrong</a></li>',
          });
        }
        if (uri.path == '/novel/cloud/1') return text;
        return listing;
      },
    );
    final book = (await catalog.browse(source, '', 1)).single;
    expect(book.title, 'Cloud');
    expect(requests.last.path, '/sort/latest-release');
    expect(covers.single.path, '/small.jpg');
    await catalog.browse(source, '', 2);
    expect(requests.last.path, '/sort/latest-release/2');
    await catalog.browse(source, 'Sea & Sky', 3);
    expect(requests.last.queryParameters, {
      'keyword': 'Sea & Sky',
      'page': '3',
    });
    final info = await catalog.details(source, book);
    expect(info.book.author, 'April');
    expect(info.book.title, 'Cloud Walk');
    expect(info.chapters.map((c) => c.title), ['Part 1', 'Part 2']);
    expect(
      await catalog.read(source, info.chapters.first),
      'Arrival\n\nTrees\n\nFog',
    );
    expect(requests, hasLength(7));
  });
  test(
    'repeated chapter IDs stop requests before a third page can be fetched',
    () async {
      final source = decodeSources(catalogIndex).sources.single;
      var calls = 0;
      final repeated = jsonEncode({
        'totalPage': 5,
        'html': '<li><a href="/novel/cloud/1">First</a></li>',
      });
      final catalog = HtmlCatalog(
        load: (uri, {source}) async => ++calls == 1 ? detail : repeated,
      );
      await expectLater(
        catalog.details(source, (
          title: 'A',
          author: '',
          url: source.base.resolve('/novel/cloud'),
        )),
        throwsA(isA<SourceFailure>()),
      );
      expect(calls, 3);
    },
  );
  test(
    'concurrent books and sequential retries never share pagination state',
    () async {
      final source = decodeSources(catalogIndex).sources.single;
      final catalog = HtmlCatalog(
        load: (uri, {source}) async {
          if (!uri.hasQuery) return detail;
          final n = uri.queryParameters['page'];
          return jsonEncode({
            'totalPage': uri.path.endsWith('sun') ? 1 : 2,
            'html': '<li><a href="${uri.path}/$n">$n</a></li>',
          });
        },
      );
      Future<BookDetails> fetch(String name) => catalog.details(source, (
        title: name,
        author: '',
        url: source.base.resolve('/novel/$name'),
      ));
      final results = await Future.wait([fetch('sun'), fetch('moon')]);
      expect(results.first.chapters.single.url.path, '/novel/sun/1');
      expect(results.last.chapters.last.url.path, '/novel/moon/2');
      expect((await fetch('moon')).chapters, results.last.chapters);
    },
  );
  test(
    'malformed or unbounded chapter payloads fail before another request',
    () async {
      final source = decodeSources(catalogIndex).sources.single;
      final repeated = '<li><a href="/same">One</a></li>' * 2;
      for (final raw in [
        jsonEncode({'html': repeated}),
        'bad',
        '[]',
        '{}',
        '{"totalPage":400,"html":"x"}',
        '{"html":12}',
        '{"totalPage":-1,"html":"x"}',
      ]) {
        var calls = 0;
        final catalog = HtmlCatalog(
          load: (uri, {source}) async => ++calls == 1 ? detail : raw,
        );
        await expectLater(
          catalog.details(source, (
            title: 'A',
            author: '',
            url: source.base.resolve('/novel/cloud'),
          )),
          throwsA(isA<SourceFailure>()),
        );
        expect(calls, 2);
      }
    },
  );
}
