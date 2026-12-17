import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.kakuyomu.jp","id":1867775413125979803,"apk":"ireader-jp-kakuyomu-v2.2.apk","name":"Kakuyomu","code":2,"version":"2.2","description":"Kakuyomu - Japanese novel site","nsfw":false,"lang":"jp"}
]''';

String page(Map<String, Object> state) {
  final data = jsonEncode({
    'props': {
      'pageProps': {'__APOLLO_STATE__': state},
    },
  });
  return '<script id="__NEXT_DATA__" type="application/json">$data</script>';
}

void main() {
  final source = decodeSources(catalogIndex).sources.single;
  const workId = '16818093095086040593';
  const partId = '18818093095086040999';
  const work = {
    'id': workId,
    'title': '海',
    'introduction': '青',
    'author': {'__ref': 'User:2'},
    'adminCoverImageUrl': '/blue.jpg',
    'tableOfContentsV2': [
      {'__ref': 'group:1'},
      {'__ref': 'group:1'},
    ],
  };
  const state = {
    'ROOT_QUERY': {
      'rankedWorks({})': {
        'nodes': [
          {'__ref': 'Work:$workId'},
          {'__ref': 'Work:$workId'},
          {'__ref': 'missing'},
        ],
      },
    },
    'Work:$workId': work,
    'User:2': {'activityName': '夏', 'name': 'Other'},
    'group:1': {
      'chapter': {'title': '第1章'},
      'episodeUnions': [
        {'__ref': 'Episode:$partId'},
        {'__typename': 'Episode', 'title': 'Paid', 'id': '123', 'paid': true},
        {'__typename': 'Promotion', 'title': 'Other', 'id': '456'},
        {'__typename': 'Episode', 'title': 'Invalid', 'id': '../other'},
      ],
    },
    'Episode:$partId': {'__typename': 'Episode', 'id': partId, 'title': '空'},
  };

  test('Kakuyomu resolves references exactly and skips locked, invalid and duplicate episodes', () async {
    final requests = <Uri>[], images = <Uri>[];
    final catalog = HtmlCatalog(
      onCover: (s, url, image) => images.add(image),
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path.contains('/episodes/')) {
          return '''<div class="chapterTitle">第一章</div><h1 class="widget-episodeTitle">空</h1>
          <div class="widget-episodeBody">
          <p><ruby>青<rp>(</rp><rt>あお</rt><rp>)</rp></ruby>い。<script>no()</script><br/>波</p>
          <p>雨<img src="https://other.org/pic.jpg">水</p></div>''';
        }
        if (uri.path == '/search') {
          return '''<h3><a href="/works/$workId">海</a></h3>
          <a class="widget-workCard-titleLabel" href="https://example.org/works/7">Other</a>''';
        }
        return page(state);
      },
    );
    final book = (await catalog.browse(source, '', 1)).single;
    expect(requests.last.path, '/rankings/all/entire');
    expect(requests.last.queryParameters, {
      'page': '1',
      'work_variation': 'all',
    });
    expect(book.author, '夏');
    expect(book.url.path, '/works/$workId');
    expect((await catalog.browse(source, '冬 & 雪', 2)).single.url, book.url);
    expect(requests.last.queryParameters, {'page': '2', 'q': '冬 & 雪'});
    final info = await catalog.details(source, book);
    expect(info.book.title, '海');
    expect(info.summary, '青');
    expect(images.last.path, '/blue.jpg');
    expect(info.chapters.single.title, '第1章 - 空');
    expect(info.chapters.single.url.path, '/works/$workId/episodes/$partId');
    expect(
      await catalog.read(source, info.chapters.single),
      '第一章\n\n空\n\n青い。\n\n波\n\n雨\n\n水',
    );
  });

  test(
    'Kakuyomu fails closed for missing or mismatched works and missing body',
    () async {
      var calls = 0;
      final catalog = HtmlCatalog(
        load: (uri, {source}) async {
          calls++;
          return page({
            ...state,
            'Work:$workId': {...work, 'id': '4'},
          });
        },
      );
      final failure = throwsA(isA<SourceFailure>());
      await expectLater(
        catalog.details(source, (
          url: source.base.resolve('/works/$workId'),
          title: 'Match',
          author: '',
        )),
        failure,
      );
      await expectLater(
        catalog.read(source, (
          url: source.base.resolve('/works/$workId/episodes/123'),
          title: 'Link',
        )),
        failure,
      );
      await expectLater(
        catalog.read(source, (
          url: source.base.resolve('/works/$workId/episodes/title'),
          title: 'Wrong',
        )),
        failure,
      );
      expect(calls, 2);
    },
  );
}
