import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';

import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'fixtures.dart';
import 'registry.dart' show MemoryStore;
import 'port_fixtures.dart';
import 'extension_fixtures.dart';

void main() {
  test('reviewed entries become local source rules with exact stable IDs', () {
    final review = decodeSources(
      '[$drama,$glace,$nativeIndexEntry,$lnReaderIndexEntry]',
    );
    expect(review.extensions.length, 2);
    expect(review.rejected, 0);
    expect(review.sources.map((e) => e.id), [
      '6394637986413384415',
      '4140598854940859954',
    ]);
    expect(review.sources.map((e) => e.version), [3, 2]);
    expect(review.sources.map((e) => e.base.host), [
      'mydramanovel.com',
      'noveldeglace.com',
    ]);
    final restored = decodeSources(encodeSources(review.sources));
    expect(restored.sources.map((e) => e.id), review.sources.map((e) => e.id));
    expect(restored.sources.first.search!.request('river', 1), '/novels/');
  });

  test(
    'a raw manifest cannot replace a reviewed port with the same ID and host',
    () async {
      final edited = sourceJson
          .replaceFirst('"shelf"', '"6394637986413384415"')
          .replaceFirst('novels.example.org', 'mydramanovel.com')
          .replaceFirst('"version": 1', '"version": 5');
      final mixed = decodeSources('[$edited,$drama]');
      expect(mixed.sources.single.name, 'MyDramaNovel');
      expect(mixed.rejected, 1);
      final registry = SourceRegistry(MemoryStore());
      await registry.install(mixed.sources, null);
      await expectLater(
        registry.install(decodeSources(edited).sources, null),
        throwsA(isA<SourceFailure>()),
      );
      expect(registry.entries.single.source.name, 'MyDramaNovel');
    },
  );

  test(
    'other package names, IDs, language, versions and files stay unavailable',
    () {
      for (final raw in [
        drama.replaceFirst('ireader.mydramanovel.en', 'ireader.edited.en'),
        drama.replaceFirst('6394637986413384415', '22'),
        drama.replaceFirst('"lang":"en"', '"lang":"de"'),
        drama.replaceFirst('"version":"2.3"', '"version":"2.8"'),
        drama.replaceFirst('"code":3', '"code":6'),
        drama.replaceFirst('-v2.3.apk', '-v3.2.apk'),
        drama.replaceFirst('"nsfw":false', '"nsfw":true'),
      ]) {
        final result = decodeSources(raw);
        expect(result.sources, isEmpty);
        expect(result.extensions, hasLength(1));
      }
    },
  );
}
