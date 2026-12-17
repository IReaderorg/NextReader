import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nextreader/features/sources/data/source_store.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';

import 'fixtures.dart';

void main() {
  test(
    'registry survives restarting the app without refreshing the network',
    () async {
      SharedPreferences.setMockInitialValues({});
      final registry = SourceRegistry(PreferenceStore());
      final source = decodeSources(sourceJson).sources.single;
      await registry.install([
        source,
      ], Uri.parse('https://index.example.org/rules.json'));
      await registry.enable(source.id, false);
      final reopened = SourceRegistry(PreferenceStore());
      await reopened.load();
      final stored = reopened.entries.single;
      expect(stored.source.name, source.name);
      expect(stored.repository?.host, 'index.example.org');
      expect(stored.enabled, isFalse);
    },
  );
}
