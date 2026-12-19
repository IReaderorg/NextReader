import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/wire.dart' as wire;
import 'package:nextreader/platform/engine_vault_io.dart';

import '../support/preference_fixtures.dart';

void main() {
  const ani = 'nextreader.tracking.v1.aniList';
  const mal = 'nextreader.tracking.v1.myAnimeList';

  test(
    'concurrent access shares a migration and retries damaged providers',
    () async {
      final old = FakeCredentialVault();
      old.entries.addAll({
        ani: 'unreadable',
        mal: 'valid',
        'other': 'preserved',
      });
      final migration = LegacyTrackerVault(old);
      final seen = <wire.Tracker>[];
      Future<bool> transfer(wire.Tracker provider, String raw) async {
        seen.add(provider);
        return raw == 'valid';
      }

      await Future.wait([
        migration.migrate(transfer),
        migration.migrate(transfer),
      ]);
      expect(seen, [wire.Tracker.aniList, wire.Tracker.myAnimeList]);
      expect(old.entries, {ani: 'unreadable', 'other': 'preserved'});
      old.entries[ani] = 'valid';
      await migration.migrate(transfer);
      old.locked = true;
      await migration.migrate(transfer);
      expect(seen, hasLength(3));
      expect(old.entries, {'other': 'preserved'});
    },
  );

  test(
    'failed transfers and raced writes never erase the old account',
    () async {
      final old = FakeCredentialVault()..entries[ani] = 'existing';
      final migration = LegacyTrackerVault(old);
      await expectLater(
        migration.migrate((_, _) async => throw StateError('failed')),
        throwsStateError,
      );
      expect(old.entries[ani], 'existing');
      final started = Completer<void>();
      final applied = Completer<void>();
      final waiting = migration.migrate((_, _) async {
        started.complete();
        await applied.future;
        return true;
      });
      await started.future;
      old.entries[ani] = 'replacement';
      applied.complete();
      await expectLater(waiting, throwsStateError);
      expect(old.entries[ani], 'replacement');
      await migration.migrate((_, raw) async => raw == 'replacement');
      expect(old.entries, isEmpty);
    },
  );
}
