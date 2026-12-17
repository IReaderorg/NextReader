import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/native_folders.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('nextreader-folders-');
  });
  tearDown(() => root.delete(recursive: true));
  const name = 'NextReader-2026-12-17T234512123456.nrb';

  test('desktop backup publishes only a complete new archive and keeps an existing file intact', () async {
    final folder = NativeFolders.desktop(pickDirectory: () async => root.uri);
    final grant = (await folder.pick())!;
    expect(grant.label, path.basename(root.path));
    // Windows' temporary directory may use an 8.3 alias such as RUNNER~1.
    expect(await FileSystemEntity.identical(grant.id, root.path), isTrue);
    expect(path.equals(grant.id, await root.resolveSymbolicLinks()), isTrue);
    final bytes = Uint8List.fromList([10, 42]);
    await folder.write(grant.id, name, bytes);
    await expectLater(
      folder.write(grant.id, name, Uint8List(1)),
      throwsA(anything),
    );
    await expectLater(
      folder.write(grant.id, '../invalid.nrb', bytes),
      throwsArgumentError,
    );
    expect(await root.list().length, 1);
    final saved = File(path.join(root.path, name));
    expect(await saved.readAsBytes(), bytes);
    await folder.release(grant.id);
    expect(await saved.exists(), isTrue);
  });

  test('Android writes via a private temporary file, cleans up even on revoked access and passes only a name to the host', () async {
    const channel = MethodChannel('dev.nextreader.app/folders');
    const id = 'content://reader/tree/123';
    final messages = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      messages.add(call.method);
      if (call.method == 'pick') return {'id': id, 'label': 'Test'};
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['id'], id);
      if (call.method == 'write') {
        expect(args['name'], name);
        expect(args.keys.toSet(), {'id', 'name', 'staging'});
        final staging = args['staging'] as String;
        expect(path.basename(staging), staging);
        expect(await File(path.join(root.path, staging)).readAsBytes(), [
          30,
          42,
        ]);
        throw PlatformException(code: 'revoked');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final folder = NativeFolders.android(temporary: () async => root);
    final grant = (await folder.pick())!;
    expect(grant.label, 'Test');
    await expectLater(
      folder.write(grant.id, name, Uint8List.fromList([30, 42])),
      throwsA(isA<PlatformException>()),
    );
    expect(await root.list().isEmpty, isTrue);
    await folder.release(grant.id);
    expect(messages, ['pick', 'write', 'release']);
  });
}
