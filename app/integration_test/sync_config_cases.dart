import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/storage/data/sync_config_store.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';

void syncConfigTests() {
  testWidgets(
    'native sync settings survive reopen, stale edits, export and clear',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-settings-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = '${directory.path}/settings.sqlite3';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      EngineSyncConfigStore open() => EngineSyncConfigStore(database: db);
      final original = open();
      final initial = await original.load();
      final configured = await original.project(
        initial.revision,
        'https://reader.supabase.co/',
        anonKey: 'synthetic-anon',
      );
      expect(configured.hasSingleKey, isTrue);
      expect(configured.libraryUrl, 'https://reader.supabase.co');
      final changed = await original.update(
        configured.revision,
        wifiSyncPort: 21301,
        maxLocalBackups: 4,
      );
      await library.releaseIdleConnections();
      final reopened = open();
      expect((await reopened.load()).wifiSyncPort, 21301);
      await expectLater(
        reopened.clear(configured.revision),
        throwsA(
          isA<SyncConfigFailure>().having(
            (e) => e.issue,
            'issue',
            SyncConfigIssue.stale,
          ),
        ),
      );
      final exported = await reopened.exportConfig(changed.revision);
      final cleared = await reopened.clear(changed.revision);
      expect(cleared.configured, isFalse);
      expect(cleared.maxLocalBackups, 4);
      final restored = await reopened.importConfig(cleared.revision, exported);
      expect(restored.readingUrl, configured.readingUrl);
      expect(restored.wifiSyncPort, 21301);
      expect(restored.revision, greaterThan(cleared.revision));
    },
  );
}
