import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('FlutterSecureStorageWindows dispatches all operations to dev.nextreader.app/vault', () async {
    final calls = <MethodCall>[];
    final backing = <String, String>{};
    const channel = MethodChannel(FlutterSecureStorageWindows.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
          final ns = args['namespace'] as String?;
          final key = args['key'] as String?;
          final scoped = ns == null ? key : '$ns:$key';
          switch (call.method) {
            case 'write':
              backing[scoped!] = args['value']! as String;
              return null;
            case 'read':
              return backing[scoped!];
            case 'containsKey':
              return backing.containsKey(scoped!);
            case 'delete':
              backing.remove(scoped!);
              return null;
            case 'readAll':
              return Map<String, String>.from(backing);
            case 'deleteAll':
              backing.clear();
              return null;
            default:
              throw MissingPluginException();
          }
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final storage = FlutterSecureStorageWindows();
    await storage.write(
      key: 'pin',
      value: 'argon2-hash',
      options: const {'storageNamespace': 'nextreader_lock'},
    );
    expect(
      await storage.read(
        key: 'pin',
        options: const {'storageNamespace': 'nextreader_lock'},
      ),
      'argon2-hash',
    );
    expect(
      await storage.containsKey(
        key: 'pin',
        options: const {'storageNamespace': 'nextreader_lock'},
      ),
      isTrue,
    );
    expect(await storage.readAll(options: const {}), {
      'nextreader_lock:pin': 'argon2-hash',
    });
    await storage.delete(
      key: 'pin',
      options: const {'storageNamespace': 'nextreader_lock'},
    );
    expect(
      await storage.read(
        key: 'pin',
        options: const {'storageNamespace': 'nextreader_lock'},
      ),
      isNull,
    );
    await storage.write(key: 'k', value: 'v', options: const {});
    await storage.deleteAll(options: const {});
    expect(await storage.readAll(options: const {}), isEmpty);
    expect(calls.map((c) => c.method), [
      'write',
      'read',
      'containsKey',
      'readAll',
      'delete',
      'read',
      'write',
      'deleteAll',
      'readAll',
    ]);
  });
}
