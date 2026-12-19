import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/data/engine_community_repository.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';

class _InterruptedSettings extends Fake implements SyncConfigStore {
  int loads = 0;
  final first = Completer<SyncConfig>();

  @override
  Future<SyncConfig> load() async {
    loads++;
    if (loads == 1) return first.future;
    throw const SyncConfigFailure(SyncConfigIssue.storage, 'load');
  }
}

void main() {
  test(
    'a settings change discards pending reads before opening the database',
    () async {
      final settings = _InterruptedSettings();
      final service = EngineCommunityRepository(settings: settings);
      final pending = expectLater(
        service.fetchOfficialPlugins(),
        throwsA(
          isA<CommunityBackendException>().having(
            (error) => error.issue,
            'issue',
            CommunityIssue.stale,
          ),
        ),
      );
      service.invalidateCache();
      settings.first.complete(const SyncConfig());
      await pending;
    },
  );

  test('configuration errors keep their recovery category and hide the provider detail', () async {
    final settings = _InterruptedSettings();
    final service = EngineCommunityRepository(settings: settings);
    final pending = expectLater(
      service.getCurrentProfile(),
      throwsA(
        isA<CommunityBackendException>()
            .having((error) => error.issue, 'issue', CommunityIssue.review)
            .having((error) => error.operation, 'operation', 'profile'),
      ),
    );
    settings.first.completeError(
      const SyncConfigFailure(SyncConfigIssue.review, 'private-detail'),
    );
    await pending;
  });

  test('concurrent community reads share the first settings load and retry a failed setup', () async {
    final settings = _InterruptedSettings();
    final service = EngineCommunityRepository(settings: settings);
    expect(settings.loads, 0);
    Matcher failure(String operation) => throwsA(
      isA<CommunityBackendException>()
          .having((error) => error.issue, 'issue', CommunityIssue.storage)
          .having((error) => error.operation, 'operation', operation),
    );
    final hub = expectLater(service.loadHubOverview(), failure('hub'));
    final catalog = expectLater(
      service.fetchOfficialPlugins(),
      failure('plugins'),
    );
    expect(settings.loads, 1);
    settings.first.completeError(
      const SyncConfigFailure(SyncConfigIssue.storage, 'load'),
    );
    await Future.wait([hub, catalog]);
    await expectLater(service.loadHubOverview(), failure('hub'));
    expect(settings.loads, 2);
  });
}
