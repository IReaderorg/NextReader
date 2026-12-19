import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/platform/secure_vault_io.dart';
import 'package:nextreader/platform/vault_operations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('separate vault clients cannot both replace the same session', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = PlatformVault('synthetic');
    final second = PlatformVault('synthetic');
    await first.replace('session', 'before');
    final results = await Future.wait([
      first.replaceIfUnchanged('session', 'before', 'renewed'),
      second.replaceIfUnchanged('session', 'before', 'superseded'),
    ]);
    expect(results, [true, false]);
    expect(await second.read('session'), 'renewed');
  });

  test(
    'an interrupted write reports its error then releases queued reads',
    () async {
      final gate = Completer<void>();
      final order = <String>[];
      final write = runVaultOperation<void>(() async {
        order.add('write');
        await gate.future;
        throw StateError('locked');
      });
      final failure = expectLater(write, throwsStateError);
      final read = runVaultOperation(() async {
        order.add('read');
        return 'stored';
      });
      await pumpEventQueue();
      final before = List.of(order);
      gate.complete();
      await failure;
      expect(await read, 'stored');
      expect(before, ['write']);
      expect(order, ['write', 'read']);
    },
  );
}
