import 'package:flutter_test/flutter_test.dart';

import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/data/source_store.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'install_script_test.dart' show Cache;
import 'visibility_case.dart' as visibility;

void main() {
  test(
    'source visibility revokes access without deleting saved grants',
    visibility.main,
  );
  test('source access is opt-in across restarts and revoked before fetching an extension', () async {
    SharedPreferences.setMockInitialValues({});
    final registry = SourceRegistry(PreferenceStore());
    final cache = Cache();
    final installer = InstallScript(
      registry,
      cache,
      digest: scriptDigest,
      available: () async => true,
    );
    await expectLater(
      installer.review(visibility.flagged, visibility.repository),
      throwsA(isA<SourceFailure>()),
    );
    expect(cache.requests, 0);
    await registry.setShowAdult(true);
    final opened = SourceRegistry(PreferenceStore());
    await opened.load();
    expect(opened.showAdult, isTrue);
    final review = await installer.review(
      visibility.flagged,
      visibility.repository,
    );
    expect(cache.requests, 1);
    await registry.setShowAdult(false);
    await expectLater(
      installer.approve(review, ['https://content.example.org']),
      throwsA(isA<SourceFailure>()),
    );
    expect(cache.saves, 0);
    final closed = SourceRegistry(PreferenceStore());
    await closed.load();
    expect(closed.showAdult, isFalse);
  });
}
