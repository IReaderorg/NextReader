import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novel543.zh","id":4061570483653548699,"apk":"ireader-zh-novel543-v2.1.apk","name":"Novel543","code":1,"version":"2.1","description":"Novel543 - Chinese novel site","nsfw":false,"lang":"zh"},
{"pkg":"ireader.quanben.zh","id":4712328156844803272,"apk":"ireader-zh-quanben-v2.1.apk","name":"Quanben","code":1,"version":"2.1","description":"","nsfw":false,"lang":"zh"},
{"pkg":"ireader.shu69.zh","id":3737326052029995756,"apk":"ireader-zh-shu69-v2.1.apk","name":"Shu69","code":1,"version":"2.1","description":"69书吧 - Chinese novel site","nsfw":false,"lang":"zh"}
]''';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  Source edition(String name) => sources.singleWhere((s) => s.name == name);
  final failure = throwsA(isA<SourceFailure>());

  test('Novel543 resolves numeric searches, directories, reversed pages and Chinese chapter text', () async {
    final site = edition('Novel543');
    final requests = <Uri>[];
    var wrong = false;
    const card = '''<li class="media"><div class="media-content"><h3><a href="/123/">雲</a></h3></div>
        <div class="media-left"><img src="/cloud.png"></div></li>''';
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/') {
          return '''<ul class="list">$card
          <li><a href="/123/"><span>雲</span></a></li>
          <li><a href="/456/"><h3>山</h3></a></li>
          <li><a href="/other/"><b>Other</b></a></li></ul>''';
        }
        if (uri.path.startsWith('/search/')) {
          return '<div class="search-list"><ul class="list">$card</ul></div>';
        }
        if (uri.path == '/123/') {
          return '''<section id="detail">
          <div class="media-content info"><h1 class="title">雲</h1><p class="meta"><span class="author">林</span></p></div>
          <div class="mod"><div class="intro">天空</div><p class="action buttons">
            <a class="button is-info" href="/${wrong ? '789' : '123'}/dir">目錄</a>
          </p></div></section>''';
        }
        if (uri.path == '/123/dir') {
          return '''<div class="chaplist"><div class="header"><button class="reverse"><span>倒序</span></button></div>
        <ul class="all"><li><a href="/123/2.html">二</a></li>
         <li><a href="/123/1.html">一</a></li>
         <li><a href="https://example.org/123/3.html">Wrong</a></li></ul></div>''';
        }
        if (uri.path == '/123/1.html') {
          return '''<div class="content py-5"><p>雨。</p><p>手機版閱讀網址</p>
          <div class="ads"><p>Banner</p></div><p>風。</p></div>''';
        }
        return fail('Unexpected route');
      },
    );
    final listed = await catalog.browse(site, '', 1);
    expect(listed.map((b) => b.title), ['雲', '山']);
    expect((await catalog.browse(site, '雲與山', 1)).single.url, listed.first.url);
    expect(requests.last.pathSegments.last, '雲與山');
    expect((await catalog.browse(site, '123', 1)).single.url, listed.first.url);
    expect(requests.last.path, '/123/');
    final detail = await catalog.details(site, listed.first);
    expect(detail.book.author, '林');
    expect(detail.summary, '天空');
    expect(detail.chapters.map((c) => c.title), ['一', '二']);
    expect(await catalog.read(site, detail.chapters.first), '雨。\n\n風。');
    wrong = true;
    await expectLater(catalog.details(site, listed.first), failure);
    expect(requests.last.path, '/123/');
  });

  test('Quanben canonicalizes AMP books and retains numeric chapter files only', () async {
    final site = edition('Quanben');
    final requests = <Uri>[];
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/n/forest/') {
          return '''<div class="list2"><h3>林</h3><p>作者:<span>雨</span></p></div>
           <div class="description"><p>树</p></div>''';
        }
        if (uri.path == '/n/forest/list.html') {
          return '''<ul class="list3"><li><a href="/amp/n/forest/21.html">二十一</a></li>
           <li><a href="https://evil.org/4.html">Wrong</a></li>
           <li><a href="/n/other/3.html">Wrong book</a></li>
           <li><a href="/n/forest/list.html">Index</a></li>
           <li><a href="2.html">二</a></li></ul>''';
        }
        if (uri.path == '/n/forest/2.html') {
          return '<div id="contentbody">雨<br/>雪<p>风</p><ins>Ad</ins></div>';
        }
        const main =
            '<div class="list2"><h3><a href="/amp/n/forest/">林</a></h3></div>';
        return uri.path == '/'
            ? '$main<ul class="list"><li><a href="/n/river/">江</a></li></ul>'
            : main;
      },
    );
    final listed = await catalog.browse(site, '', 1);
    expect(listed.map((b) => b.title), ['林', '江']);
    expect(listed.first.url.path, '/n/forest/');
    expect((await catalog.browse(site, '林 & 水', 1)).single, listed.first);
    expect(requests.last.queryParameters, {
      'a': 'search',
      'c': 'book',
      'keywords': '林 & 水',
    });
    final info = await catalog.details(site, listed.first);
    expect(info.book.author, '雨');
    expect(info.summary, '树');
    expect(info.chapters.map((c) => c.title), ['二', '二十一']);
    expect(await catalog.read(site, info.chapters.first), '雨\n\n雪\n\n风');
  });

  test('Shu69 posts one bounded title and keeps chapter continuation on the selected site', () async {
    final site = edition('Shu69');
    const result =
        '<div class="book-coverlist"><a class="cover" href="/book/sea/"><img src="/cover.jpg"></a><h4 class="name">海</h4></div>';
    final requests = <Uri>[];
    var redirect = false;
    final client = SourceHttp(
      createClient: () => MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url, site.base.resolve('/search'));
        expect(request.headers.containsKey('cookie'), isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(Uri.splitQueryString(request.body), {'searchkey': '书 & 海'});
        if (redirect) {
          return http.Response(
            '',
            307,
            headers: {'location': 'https://example.com/gone'},
          );
        }
        return http.Response.bytes(utf8.encode(result), 200);
      }),
    );
    final catalog = HtmlCatalog(
      postSearch: client.postSearch,
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/book/sea/') {
          return '''<h1>海</h1><div class="caption-bookinfo"><p><a title="林">人</a></p></div>
          <div id="bookIntro">浪</div><dd class="all"><a href="/book/sea/list.html">All</a></dd>''';
        }
        if (uri.path.startsWith('/book/sea/list')) {
          final next = uri.path.endsWith('list.html');
          return '''<dl class="panel-chapterlist"><dd><a href="/book/sea/${next ? 1 : 2}.html">${next ? '一' : '二'}</a></dd></dl>
          <div class="listpage"><a class="onclick" href="${next ? '/book/sea/list2.html' : 'javascript:void(0);'}">下一页</a></div>''';
        }
        if (uri.path == '/book/sea/1.html') {
          return '<div id="chaptercontent"><p>海水。</p><p>69书吧</p></div>';
        }
        return result;
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.path, '/rank/allvisit/1.html');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.latest, 2)).single,
      book,
    );
    expect(requests.last.path, '/rank/lastupdate/2.html');
    expect((await catalog.browse(site, '书 & 海', 1)).single, book);
    final detail = await catalog.details(site, book);
    expect(detail.book.author, '林');
    expect(detail.summary, '浪');
    expect(detail.chapters.map((c) => c.title), ['一', '二']);
    expect(await catalog.read(site, detail.chapters.first), '海水。');
    redirect = true;
    await expectLater(catalog.browse(site, '书 & 海', 1), failure);
    await expectLater(catalog.browse(site, 'x' * 513, 1), failure);
  });
}
