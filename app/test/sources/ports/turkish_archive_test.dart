import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/data/ports/turkish_archive.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.fenrirscans.tu","id":3038477531460102180,"apk":"ireader-tu-fenrirscans-v2.1.apk","name":"FenrirScans","code":1,"version":"2.1","description":"Fenrir Scans Türkçe romanları","nsfw":true,"lang":"tu"},
{"pkg":"ireader.novelokur.tu","id":7538357009551148185,"apk":"ireader-tu-novelokur-v2.1.apk","name":"NovelOkur","code":1,"version":"2.1","description":"Novel Okur Türkçe roman arşivi ve ücretsiz bölümleri","nsfw":true,"lang":"tu"}
]''';

void main() {
  final editions = decodeSources(catalogIndex).sources;
  final failure = throwsA(isA<SourceFailure>());
  test('the two archive forms stay behind the publisher flag', () {
    expect(editions.map((s) => s.name), ['FenrirScans', 'NovelOkur']);
    expect(editions.map((s) => s.edition!.adult), everyElement(isTrue));
    expect(
      decodeSources(catalogIndex.replaceAll('"nsfw":true', '"nsfw":false'))
          .sources,
      isEmpty,
    );
  });
  test('an anonymous public form is never persisted or forwarded to another installation', () async {
    final first = editions.first as TurkishSource;
    final other = editions.last as TurkishSource;
    final form = first.listingForm(
      'starlab_ajax={"nonce":"ephemeral"}',
      'Rain',
      1,
    );
    final transport = SourceHttp(
      createClient: () =>
          fail('must reject the form before opening a connection'),
    );
    await expectLater(transport.postArchive(other, form), failure);
    expect(encodeSources(editions), isNot(contains('ephemeral')));
    expect(
      () => first.fields(
        first.listingForm('starlab_ajax={"nonce":"ephemeral"}', 'a' * 513, 1),
      ),
      failure,
    );
  });
  for (final site in editions) {
    final fenrir = site.name == 'FenrirScans';
    final base = site.base.origin;

    test(
      '${site.name} title search uses the current anonymous form and exact same-site route',
      () async {
        final calls = <http.Request>[];
        var redirect = false, missing = false;
        final token = fenrir
            ? 'var starlab_ajax = {"nonce":"public123"};'
            : "formData.append('nonce','public123')";
        final card = fenrir
            ? '<div class="novel-card-dark"><div class="novel-card-title-dark"><a href="$base/novel/rain/">Yağmur</a></div></div>'
            : '<a class="novel-card-horizontal" href="$base/novel/rain/"><span class="title">Yağmur</span></a>';
        final transport = SourceHttp(
          createClient: () => MockClient((request) async {
            calls.add(request);
            expect(request.url.origin, base);
            expect(request.headers.containsKey('cookie'), isFalse);
            if (request.method == 'GET') {
              expect(request.url.path, '/novel/');
              return http.Response.bytes(
                utf8.encode('<script>${missing ? '' : token}</script>$card'),
                200,
              );
            }
            expect(request.url.path, '/wp-admin/admin-ajax.php');
            final fields = Uri.splitQueryString(request.body);
            expect(
              fields['action'],
              fenrir ? 'filter_novels_archive' : 'load_more_novels',
            );
            expect(fields['search'], 'Göl & Yağmur');
            expect(fields['nonce'], 'public123');
            expect(fields['page'], '2');
            if (redirect) {
              return http.Response(
                '',
                302,
                headers: {'location': 'https://example.org/'},
              );
            }
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'success': true,
                  'data': {'current_page': 2, 'max_pages': 3, 'html': card},
                }),
              ),
              200,
            );
          }),
        );
        final catalog = HtmlCatalog(
          load: transport.get,
          postArchive: transport.postArchive,
          worker: <T>(T Function() parse) => Isolate.run(parse),
        );
        final book = (await catalog.browse(site, '', 1)).single;
        expect(book.title, 'Yağmur');
        expect((await catalog.browse(site, 'Göl & Yağmur', 2)).single, book);
        expect(calls.map((r) => r.method), ['GET', 'GET', 'POST']);
        redirect = true;
        await expectLater(catalog.browse(site, 'Göl & Yağmur', 2), failure);
        missing = true;
        await expectLater(catalog.browse(site, 'Göl & Yağmur', 2), failure);
        expect(calls.last.method, 'GET');
      },
    );

    test(
      '${site.name} skips locked, foreign and nonchapter routes in public inline rows',
      () async {
        String row(String title, String href, {bool locked = false}) =>
            '<a class="chapter-item chapter-title-link ${locked ? 'locked' : ''}" href="$href"><span class="chapter-title">$title</span></a>';
        final catalog = HtmlCatalog(
          load: (url, {source}) async {
            if (url.path.startsWith('/chapter/')) {
              return '<article id="${fenrir ? 'htmlContent' : 'chapterContent'}"><p>Bir gün.</p></article>';
            }
            return '''<h1 class="novel-title-main novel-title">Yağmur</h1>
           <div class="description-full" id="novelSynopsis">Yaz</div>
           <div class="chapter-list chapters-list">${row('Bölüm 1', '$base/chapter/1/')}
             ${row('Bölüm 2', '$base/chapter/2/', locked: true)}
             ${row('Bölüm 3', 'https://example.org/chapter/3/')}
             ${row('Bölüm 4', '$base/posts/4/')}</div>''';
          },
        );
        final info = await catalog.details(site, (
          title: 'Rain',
          author: '',
          url: site.base.resolve('/novel/rain/'),
        ));
        expect(info.book.title, 'Yağmur');
        expect(info.summary, 'Yaz');
        expect(info.chapters.single.title, 'Bölüm 1');
        expect(await catalog.read(site, info.chapters.single), 'Bir gün.');
      },
    );
  }

  test('FenrirScans advances verified pages and refuses changed ranges, repeated pages and locked chapters', () async {
    final site = editions.singleWhere((s) => s.name == 'FenrirScans');
    final base = site.base.origin;
    var mode = 'ok';
    final transport = SourceHttp(
      createClient: () => MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            '<script>starlab_ajax={"nonce":"public123"}</script><div class="chapters-pagination-nav" data-novel-id="9"></div>',
            200,
          );
        }
        expect(request.url, site.base.resolve('/wp-admin/admin-ajax.php'));
        final fields = Uri.splitQueryString(request.body);
        expect(fields['action'], 'get_all_novel_chapters');
        expect(fields['novel_id'], '9');
        final current = int.parse(fields['page']!);
        final n = mode == 'repeat' ? 1 : 3 - current;

        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'success': true,
              'data': {
                'current_page': mode == 'wrong' ? current + 1 : current,
                'total_pages': mode == 'large'
                    ? 33
                    : mode == 'changed' && current == 2
                    ? 3
                    : 2,
                'chapters': [
                  {'text': 'Bölüm $n', 'value': '$base/chapter/$n/'},
                  {
                    'text': 'Locked',
                    'value': '$base/chapter/5/',
                    'locked': true,
                  },
                  {
                    'text': 'Foreign',
                    'value': 'https://example.org/chapter/4/',
                  },
                ],
              },
            }),
          ),
          200,
        );
      }),
    );
    final catalog = HtmlCatalog(
      load: transport.get,
      postArchive: transport.postArchive,
    );
    final book = (
      title: 'Rain',
      author: '',
      url: site.base.resolve('/novel/rain/'),
    );
    final detail = await catalog.details(site, book);
    expect(detail.chapters.map((c) => c.title), ['Bölüm 1', 'Bölüm 2']);
    for (final invalid in ['wrong', 'large', 'changed', 'repeat']) {
      mode = invalid;
      await expectLater(catalog.details(site, book), failure);
    }
  });
}
