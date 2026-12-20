import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'the offline license viewer includes bundled fonts and credits',
    () async {
      registerAssetLicenses();
      registerAssetLicenses();
      final expected = {
        'IReader translations': 'NextReader interface translations',
        'IReader': '1773288d520e6e45fbd0f71abe347c12f1f5a4a8',
        'Iris UI Kit': 'Markus-Q',
        'Roboto': 'Copyright 2011 Google Inc.',
        'Lora': 'The Lora Project Authors',
        'Noto Naskh Arabic': 'Copyright 2014 Google Inc.',
        'NextReader UI': 'NextReader UI fallback fonts',
      };
      final found = <String>[];
      await for (final entry in LicenseRegistry.licenses) {
        for (final name in entry.packages.where(expected.containsKey)) {
          final text = entry.paragraphs.map((p) => p.text).join(' ');
          expect(text, contains(expected[name]!));
          expect(
            text,
            contains(
              const {
                    'Lora',
                    'Noto Naskh Arabic',
                    'NextReader UI',
                  }.contains(name)
                  ? 'SIL OPEN FONT LICENSE'
                  : 'Apache License',
            ),
          );
          if (name == 'NextReader UI') {
            for (final family in [
              'Bengali',
              'Devanagari',
              'Malayalam',
              'Tamil',
              'Sinhala',
              'Thai',
              'JP',
              'KR',
              'SC',
              'TC',
            ]) {
              expect(text, contains('NextReader UI $family'));
            }
            expect(text, contains('Copyright 2025 The Noto Project Authors'));
            expect(text, contains("Reserved Font Name 'Source'"));
            expect('SIL OPEN FONT LICENSE'.allMatches(text), hasLength(7));
          }
          found.add(name);
        }
      }
      expect(found, unorderedEquals(expected.keys));
    },
  );
}
