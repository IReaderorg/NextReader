import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/engine.dart';

void androidScheduleCase() {
  testWidgets('scheduled refresh checks the current SQLite privacy choice', (
    tester,
  ) async {
    final db = await EngineDatabase().path;
    final root = await File(db).parent.resolveSymbolicLinks();
    if (!RegExp(r'^/data/(user/0|data)/dev\.nextreader\.app\.probe/files$')
        .hasMatch(root)) {
      fail('This check needs the isolated integration package.');
    }
    const key = 'flutter.incognito';
    await api.kvImport(db: db, entries: const []);
    final before = (await api.kvGetAll(db: db))
        .where((entry) => entry.key == key)
        .firstOrNull;
    addTearDown(() async {
      if (before == null) {
        await api.kvRemove(db: db, key: key);
      } else {
        await api.kvSet(
          db: db,
          key: key,
          valueType: before.valueType,
          valueJson: before.valueJson,
        );
      }
    });
    const channel = MethodChannel('dev.nextreader.app/notifications');
    Future<void> check(bool private) async {
      await api.kvSet(
        db: db,
        key: key,
        valueType: 'Bool',
        valueJson: private.toString(),
      );
      // An incomplete draft cannot enroll a worker or ask for permission.
      // In private mode the scheduler must refuse before reading the draft.
      await expectLater(
        channel.invokeMethod<Object>(
          'prepareLibrarySchedule',
          const <String, Object>{},
        ),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'reason',
            private ? 'unavailable' : 'downloads.storage',
          ),
        ),
      );
    }

    await check(false);
    await check(true);
    await check(false);
  });
}
