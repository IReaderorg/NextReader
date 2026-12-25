import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/plugins/data/engine_plugin_store.dart';
import 'package:nextreader/features/plugins/domain/plugins.dart';

void pluginTests() {
  testWidgets('a timer plugin upgrades, reopens and rolls back offline', (
    _,
  ) async {
    final folder = await Directory.systemTemp.createTemp('reader-plugins-');
    addTearDown(() => folder.delete(recursive: true));
    EnginePluginStore open() => EnginePluginStore(directory: folder.path);
    Uint8List timer(int version, int focus) => Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'id': 'example.timer',
          'name': 'Focus',
          'abi': 1,
          'kind': 'timer',
          'author': 'Offline fixture',
          'version': version,
          'description': 'Quiet sessions',
          'config': {
            'focusMinutes': focus,
            'shortBreakMinutes': 5,
            'longBreakMinutes': 15,
            'rounds': 4,
          },
        }),
      ),
    );
    final store = open();
    final initial = await store.load();
    expect(initial.installed, isEmpty);
    final first = timer(1, 25);
    final second = timer(2, 20);
    final review = await store.inspect(first);
    final digest = review.info.sha256;
    final wrongFile = throwsA(
      isA<PluginFailure>().having(
        (e) => e.issue,
        'issue',
        PluginIssue.mismatch,
      ),
    );
    await expectLater(
      store.importFile(second, digest, initial.revision),
      wrongFile,
    );
    final saved = await store.importFile(first, digest, initial.revision);
    final item = saved.installed.single;
    expect(item.timer.last.restMinutes, 15);
    expect(item.timer.first.focusMinutes, 25);
    final disabled = await store.change(
      item.info.id,
      PluginAction.disable,
      saved.revision,
    );
    final next = await store.inspect(second);
    await open().importFile(second, next.info.sha256, disabled.revision);
    final reopened = await open().load();
    expect(reopened.installed.single.enabled, isFalse);
    expect(reopened.installed.single.timer.first.focusMinutes, 20);
    expect(reopened.installed.single.selectionKey, item.selectionKey);
    await expectLater(
      store.change(item.info.id, PluginAction.remove, disabled.revision),
      throwsA(
        isA<PluginFailure>().having((e) => e.issue, 'issue', PluginIssue.stale),
      ),
    );
    final restored = await store.change(
      item.info.id,
      PluginAction.rollback,
      reopened.revision,
    );
    expect(restored.installed.single.info.sha256, digest);
    final removed = await store.change(
      item.info.id,
      PluginAction.remove,
      restored.revision,
    );
    expect(removed.installed, isEmpty);
  });
}
