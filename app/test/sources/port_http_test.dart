import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';

import 'port_fixtures.dart';

void main() {
  test('pinned native request profiles apply only to approved page loads and redirects', () async {
    final calls = <http.Request>[];
    final client = SourceHttp(
      createClient: () => MockClient((request) async {
        calls.add(request);
        if (request.url.path == '/roman/') {
          return http.Response('', 302, headers: {'location': '/catalog/'});
        }
        return http.Response('', 200);
      }),
    );
    final catalog = HtmlCatalog(load: client.get);
    final fr = decodeSources(glace).sources.single;
    final en = decodeSources(drama).sources.single;
    await client.get(Uri.parse('https://example.org/repository.json'));
    await catalog.browse(fr, 'query', 1);
    await catalog.browse(en, '', 1);
    expect(calls.first.headers.containsKey('user-agent'), isFalse);
    expect(calls.first.headers.containsKey('cache-control'), isFalse);
    expect(calls.map((request) => request.url.path), [
      '/repository.json',
      '/roman/',
      '/catalog/',
      '/novels/',
    ]);
    for (final call in calls.skip(1)) {
      expect(call.headers['cache-control'], 'max-age=0');
      expect(
        call.headers['user-agent'],
        contains(
          call.url.host == 'mydramanovel.com'
              ? 'Chrome/136.0.6478.71'
              : 'Chrome/114.0.0.0',
        ),
      );
      expect(call.headers.containsKey('authorization'), isFalse);
      expect(call.headers.containsKey('cookie'), isFalse);
    }
  });
}
