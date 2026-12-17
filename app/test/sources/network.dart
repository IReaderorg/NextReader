import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

Future<void> main() async {
  const base = 'https://novels.example.org';
  final client = SourceHttp(
    createClient: () => MockClient((request) async {
      if (request.followRedirects) {
        throw StateError('Automatic redirects allowed');
      }
      return switch (request.url.path) {
        '/ok' => http.Response('Welcome', 200),
        '/redirect' => http.Response('', 302, headers: {'location': '/ok'}),
        '/loop' => http.Response('', 302, headers: {'location': '/loop'}),
        '/over' => http.Response('way too much', 200),
        '/offsite' => http.Response(
          '',
          302,
          headers: {'location': 'https://other.org'},
        ),
        _ => throw StateError('Sent an offsite request'),
      };
    }),
  );
  if (await client.get(Uri.parse('$base/redirect')) != 'Welcome') {
    throw StateError('internal redirect');
  }
  for (final path in ['offsite', 'over', 'loop']) {
    try {
      await client.get(Uri.parse('$base/$path'), limit: 6);
      throw StateError('Should reject $path');
    } on SourceFailure {
      continue;
    }
  }
}
