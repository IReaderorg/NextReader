import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';

import 'package:nextreader/features/sources/domain/source.dart';

import 'extension_fixtures.dart';
import 'fixtures.dart';

void main() {
  test(
    'recognizes the three published indexes without installing any code',
    () {
      final result = decodeSources(
        '[$nativeIndexEntry,$lnReaderIndexEntry,$bundleIndexEntry]',
      );
      expect(result.sources, isEmpty);
      expect(result.rejected, 0);
      final [native, plugin, bundle] = result.extensions;
      expect(native.id, '7550046916586684998');
      expect(native.format, ExtensionFormat.ireader);
      expect(native.packageName, 'ireader.noveldex.en');
      expect(native.code, 15);
      expect(native.files.map((file) => file.toString()), [
        'apk/ireader-en-noveldex-v2.15.apk',
        'jar/ireader-en-noveldex-v2.15.jar',
      ]);
      expect(plugin.format, ExtensionFormat.lnreader);
      expect(plugin.id, '1000861571064');
      expect(plugin.packageName, 'anf.net');
      expect(plugin.files.single.host, 'raw.githubusercontent.com');
      expect(bundle.format, ExtensionFormat.ireaderJs);
      expect(bundle.id, '3970612267773145070');
      expect(bundle.initializer, 'initFreeWebNovel');
    },
  );

  test('leaves declarative entries installable in a mixed index', () {
    final result = decodeSources(
      '[$sourceJson,$legadoJson,$lnReaderIndexEntry,$nativeIndexEntry,{}]',
    );
    expect(result.sources.length, 2);
    expect(result.rejected, 1);
  });

  test(
    'keeps exact signed IDs, escaped keys and numeric text on Dart and JS',
    () {
      for (final id in ['9223372036854775807', '-9223372036854775808', '17']) {
        final raw = nativeIndexEntry
            .replaceFirst('7550046916586684998', id)
            .replaceFirst('"id":', r'"\u0069d" : ')
            .replaceFirst('NovelDex', r'Text \"id\":7550046916586684998');
        final item = decodeSources(raw).extensions.single;
        expect(item.id, id);
        expect(item.name, 'Text "id":7550046916586684998');
      }
      for (final id in [
        '9223372036854775808',
        '-9223372036854775809',
        '7550046916586684998.0',
        '9e18',
      ]) {
        expect(
          () => decodeSources(
            nativeIndexEntry.replaceFirst('7550046916586684998', id),
          ),
          throwsA(isA<SourceFailure>()),
        );
      }
    },
  );
  test('deduplicates by runtime, package and source ID, and rejects ambiguous paths', () {
    final duplicate = nativeIndexEntry.replaceFirst(
      'noveldex.en',
      'alternate.en',
    );
    final repeatedPackage = nativeIndexEntry.replaceFirst(
      '7550046916586684998',
      '1',
    );
    final traversal = nativeIndexEntry.replaceFirst('ireader-en-', '../');
    final unsafeURL = lnReaderIndexEntry.replaceFirst(
      '"url":"https:',
      '"url":"http:',
    );
    final mixed = decodeSources(
      '[$nativeIndexEntry,$duplicate,$repeatedPackage,$traversal,$unsafeURL]',
    );
    expect(mixed.extensions.single.id, '7550046916586684998');
    expect(mixed.rejected, 4);
    final withSpace = decodeSources(
      nativeIndexEntry.replaceFirst('en-noveldex', 'en-project gutenberg'),
    );
    expect(
      withSpace.extensions.single.files.first.toString(),
      contains('project%20gutenberg'),
    );
  });
  test(
    'keeps distinct LNReader plugin identities despite a Java hash collision',
    () {
      final a = lnReaderIndexEntry.replaceFirst('anf.net', 'Aa');
      final b = lnReaderIndexEntry.replaceFirst('anf.net', 'BB');
      final plugins = decodeSources('[$a,$b,$a]').extensions;
      expect(plugins.map((p) => p.packageName), ['Aa', 'BB']);
      expect(plugins.first.id, plugins.last.id);
    },
  );
}
