import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'public_fixtures.dart';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  test('all public recipe identities round trip exactly', () {
    expect(sources.map((s) => s.name), unorderedEquals(samples.keys));
    expect(
      decodeSources(encodeSources(sources)).sources.map((s) => s.id),
      sources.map((s) => s.id),
    );
  });
  for (final source in sources) {
    final fixture = samples[source.name]!;
    test(
      '${source.name} requests only reviewed public pages and reads in publisher order',
      () async {
        final history = <Uri>[];
        final httpClient = SourceHttp(
          createClient: () => MockClient((request) async {
            final url = request.url;
            expect(url.origin, source.base.origin);
            history.add(url);
            if (request.method == 'POST') {
              expect(request.bodyFields, fixture.form);
              expect(
                url.path,
                source.name == 'ScribbleHub'
                    ? '/wp-admin/admin-ajax.php'
                    : '/novel/sea/ajax/chapters/',
              );
              return http.Response(fixture.archive!, 200);
            }
            if (url.path == fixture.book) {
              return http.Response(fixture.details, 200);
            }
            if (url.path == '/one/') return http.Response(fixture.chapter, 200);
            if (url.path == '/ajax/chapter-archive') {
              expect(url.queryParameters, {'novelId': '789'});
              return http.Response(fixture.archive!, 200);
            }
            if (history.length == 1) {
              expect(url, source.base.resolve(fixture.listing));
              return http.Response(fixture.index, 200);
            }
            expect(
              url,
              source.base.resolve(
                fixture.search.replaceFirst(
                  '{q}',
                  Uri.encodeComponent(fixture.query),
                ),
              ),
            );
            return http.Response(fixture.searchIndex ?? fixture.index, 200);
          }),
        );
        final catalog = HtmlCatalog(
          load: httpClient.get,
          postChapters: httpClient.postChapters,
        );
        final book = (await catalog.browse(
          source,
          '',
          source.browse!.paginated ? 3 : 1,
        )).single;
        expect(book.title, 'Sea');
        expect((await catalog.browse(source, fixture.query, 1)).single, book);
        final info = await catalog.details(source, book);
        expect(info.book.author, fixture.author);
        expect(info.summary, 'Blue');
        expect(info.chapters.first.title, fixture.first);
        expect(
          await catalog.read(source, info.chapters.first),
          fixture.heading.isEmpty ? 'Wave' : '${fixture.heading}\n\nWave',
        );
        expect(history, hasLength(fixture.archive == null ? 4 : 5));
      },
    );
  }
  test(
    'form recipes reject changed origins, injected fields and unrelated paths',
    () async {
      final httpClient = SourceHttp(
        createClient: () =>
            MockClient((request) async => fail('unexpected request')),
      );
      for (final source in sources) {
        for (final token in [
          '-1',
          '/wp-admin/users/',
          '//other.org/path/',
          '12&action=other',
          '/novel/../admin/',
        ]) {
          await expectLater(
            httpClient.postChapters(source, token, alternate: false),
            throwsA(isA<SourceFailure>()),
          );
        }
      }
    },
  );
}
