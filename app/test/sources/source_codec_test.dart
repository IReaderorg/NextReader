import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';

import 'package:nextreader/features/sources/domain/source.dart';

import 'fixtures.dart';

void main() {
  test('preview a JSON repository before installing any sources', () {
    final result = decodeSources(
      '{"sources": [$sourceJson, {"apk":"broken.apk"}]}',
    );
    final source = result.sources.single;
    expect(result.rejected, 1);
    expect(source.name, 'Online shelf');
    expect(source.browse!.request('', 2).toString(), '/popular/2');
    expect(
      source.search!.request('fire & rain', 1).toString(),
      '/search?q=fire%20%26%20rain&p=1',
    );
    expect(decodeSources(encodeSources([source])).sources.single.id, source.id);
  });
  test(
    'reject non-HTTPS, credentials, local hosts, scripts and foreign paths',
    () {
      for (final value in [
        'http://novels.example.org',
        'https://127.0.0.1',
        'https://username@example.org',
        'https://host.local',
        'https://0x7f000001',
      ]) {
        expect(
          () => decodeSources(
            sourceJson.replaceAll('https://novels.example.org/', value),
          ),
          throwsA(isA<SourceFailure>()),
        );
      }
      for (final value in [
        '//another.org/list',
        'https://host.org',
        'javascript:alert(1)',
      ]) {
        expect(
          () => decodeSources(sourceJson.replaceAll('/popular/{page}', value)),
          throwsA(isA<SourceFailure>()),
        );
      }
      expect(
        () => decodeSources(
          sourceJson.replaceFirst('article', '<js>fetch()</js>'),
        ),
        throwsA(isA<SourceFailure>()),
      );
    },
  );
  test('imports CSS-only Legado search sources', () {
    final legacy = decodeSources(legadoJson).sources.single;
    expect(legacy.name, 'Stories');
    expect(legacy.search!.request('river', 2), '/search?q=river&page=2');
  });
}
