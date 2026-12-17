import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'madara_fixtures.dart';

void main() {
  final sources = decodeSources(madaraIndex).sources;

  test(
    'only the approved package, version, filename and published identity work',
    () {
      expect(sources, hasLength(36));
      final stored = decodeSources(encodeSources(sources)).sources;
      expect(stored.map((s) => s.id), sources.map((s) => s.id));
      for (final modified in [
        madaraIndex.replaceFirst('ireader.armtl.ar', 'ireader.bad.ar'),
        madaraIndex.replaceFirst('2849828800266938903', '46'),
        madaraIndex.replaceFirst('ireader-ar-armtl-v2.2.apk', 'other.apk'),
        madaraIndex.replaceFirst('"code":2', '"code":3'),
        madaraIndex.replaceFirst('"version":"2.2"', '"version":"2.3"'),
        madaraIndex.replaceFirst('"nsfw":false', '"nsfw":true'),
      ]) {
        final review = decodeSources(modified);
        expect(review.sources, hasLength(35));
        expect(review.extensions.single.name, 'Armtl');
      }
    },
  );

  test('only a numeric rating ID can trigger a form and static chapters still work', () async {
    final source = sources.first;
    final book = (
      title: 'book',
      author: '',
      url: source.base.resolve('/story/sea/'),
    );
    for (final id in ['', '4&action=other', '0', '-8', '1' * 21]) {
      final catalog = HtmlCatalog(
        load: (uri, {source}) async =>
            details.replaceFirst('471', id) + chapters,
        postChapters: (source, value, {required alternate}) async =>
            fail('unexpected form'),
      );
      expect(
        (await catalog.details(source, book)).chapters.map((c) => c.title),
        ['Opening', 'Finale'],
      );
    }
  });

  test('form submissions reject arbitrary IDs and redirects', () async {
    var requests = 0;
    final transport = SourceHttp(
      createClient: () => MockClient((request) async {
        requests++;
        expect(request.followRedirects, isFalse);
        return http.Response(
          '',
          307,
          headers: {'location': 'https://other.example.org/'},
        );
      }),
    );
    final source = sources.first;
    for (final id in ['not-a-number', '1&action=other', '471']) {
      await expectLater(
        transport.postChapters(source, id, alternate: false),
        throwsA(isA<SourceFailure>()),
      );
    }
    expect(requests, 1);
  });

  for (final source in sources) {
    test(
      '${source.name} browses, searches, posts a chapter form and reads sanitized text',
      () async {
        final requests = <http.Request>[];
        final transport = SourceHttp(
          createClient: () => MockClient((request) async {
            requests.add(request);
            final uri = request.url;
            expect(uri.origin, source.base.origin);
            expect(request.headers['referer'], source.base.origin);
            expect(request.headers['user-agent'], contains('Chrome/104.'));
            expect(request.headers.containsKey('cookie'), isFalse);
            expect(request.headers.containsKey('authorization'), isFalse);
            if (request.method == 'POST') {
              expect(request.bodyFields, {
                'action': 'manga_get_chapters',
                'manga': '471',
              });
              if (uri.path == '/wp-admin/admin-ajax.php') {
                return http.Response('<div></div>', 200);
              }
              expect(uri.path, '/ajax/chapters/');
              return http.Response(chapters, 200);
            }
            expect(request.method, 'GET');
            if (uri.path == '/story/sea/1') return http.Response(chapter, 200);
            if (uri.path == '/story/sea/') return http.Response(details, 200);
            if (uri.queryParameters.containsKey('s')) {
              expect(uri.queryParameters, {
                's': 'a & 雪',
                'post_type': 'wp-manga',
                'op': '',
                'author': '',
                'artist': '',
                'release': '',
                'adult': '',
              });
              return http.Response(results, 200);
            }
            return http.Response(listing, 200);
          }),
        );
        final catalog = HtmlCatalog(
          load: transport.get,
          postChapters: transport.postChapters,
        );
        final archive = switch (source.name) {
          'LunarLetters' ||
          'LightNovelHeaven' ||
          'SleepyTranslations' => 'series',
          'TurkceLightNovels' => 'light-novel',
          'Zinnovel' => 'manga',
          _ => 'novel',
        };
        final book = (await catalog.browse(source, '', 1)).single;
        expect(book.title, 'Sea');
        expect(requests.first.url.path, '/$archive/');
        expect(requests.first.url.query, 'm_orderby=latest');
        expect((await catalog.browse(source, '', 3)).single, book);
        expect(requests.last.url.path, '/$archive/page/3/');
        expect((await catalog.browse(source, 'a & 雪', 1)).single, book);
        final info = await catalog.details(source, book);
        expect(info.book.title, 'Sea and sky');
        expect(info.book.author, 'R. Tide');
        expect(info.summary, 'Along the coast.\n\nA light rain.');
        expect(info.chapters.map((c) => c.title), ['Opening', 'Finale']);
        expect(
          await catalog.read(source, info.chapters.first),
          'Opening\n\nLow tide.\n\nSunset.',
        );
        expect(requests, hasLength(7));
      },
    );
  }
}
