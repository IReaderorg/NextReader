import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/native_folders.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:path/path.dart' as path;

import 'storage_test.dart' show RecordingArchive;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('nextreader-folders-');
  });
  tearDown(() => root.delete(recursive: true));
  const name = 'NextReader-2026-12-17T234512123456.nrb';

  test(
    'desktop publishes via the archive using the canonical original grant',
    () async {
      final folder = NativeFolders.desktop(pickDirectory: () async => root.uri);
      final grant = (await folder.pick())!;
      expect(grant.label, path.basename(root.path));
      // Windows' temporary directory may use an 8.3 alias such as RUNNER~1.
      expect(await FileSystemEntity.identical(grant.id, root.path), isTrue);
      expect(path.equals(grant.id, await root.resolveSymbolicLinks()), isTrue);
      final archive = RecordingArchive();
      await folder.write(grant.id, name, archive);
      expect(archive.requests.single, (
        directory: grant.id,
        name: name,
        stageForAndroid: false,
      ));
      expect(await root.list().isEmpty, isTrue);
      await expectLater(
        folder.write(grant.id, '../invalid.nrb', archive),
        throwsArgumentError,
      );
      expect(archive.requests, hasLength(1));
      final saved = File(path.join(root.path, name));
      await saved.writeAsBytes([10, 42]);
      final collision = StateError('backup already exists');
      archive.onExport = (_, _) async => throw collision;
      await expectLater(
        folder.write(grant.id, name, archive),
        throwsA(same(collision)),
      );
      archive.onExport = (_, _) async => 'unexpected-stage';
      await expectLater(
        folder.write(grant.id, name, archive),
        throwsStateError,
      );
      await folder.release(grant.id);
      expect(await root.list().length, 1);
      expect(await saved.readAsBytes(), [10, 42]);
    },
  );

  test('locking during folder resolution blocks desktop export', () async {
    final folder = NativeFolders.desktop(pickDirectory: () async => root.uri);
    final grant = (await folder.pick())!;
    final archive = RecordingArchive();
    var approved = true;
    final pending = folder.write(
      grant.id,
      name,
      archive,
      stillApproved: () => approved,
    );
    approved = false;
    await expectLater(pending, throwsStateError);
    expect(archive.requests, isEmpty);
  });

  test('desktop refuses a grant replaced with a directory link', () async {
    final chosen = await Directory(path.join(root.path, 'chosen')).create();
    final folder = NativeFolders.desktop(pickDirectory: () async => chosen.uri);
    final grant = (await folder.pick())!;
    final moved = await chosen.rename(path.join(root.path, 'moved'));
    await Link(chosen.path).create(moved.path);
    final archive = RecordingArchive();
    await expectLater(folder.write(grant.id, name, archive), throwsStateError);
    expect(archive.requests, isEmpty);
  });

  test(
    'a malformed persisted grant cannot be normalized into a valid one',
    () async {
      final chosen = await Directory(path.join(root.path, 'chosen')).create();
      final folder = NativeFolders.desktop(pickDirectory: () async => root.uri);
      final archive = RecordingArchive();
      await expectLater(
        folder.write(path.join(chosen.path, '..'), name, archive),
        throwsStateError,
      );
      expect(archive.requests, isEmpty);
    },
  );

  group('Android', () {
    const channel = MethodChannel('dev.nextreader.app/folders');
    const id = 'content://reader/tree/123';
    const stage = '.nextreader-0123456789abcdef0123456789abcdef.tmp';
    late NativeFolders folder;
    late Directory staging;
    Future<String> prepare() async =>
        (await staging.create()).resolveSymbolicLinks();
    late List<String> messages;
    late bool revoked;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() {
      staging = Directory(path.join(root.path, 'nextreader-manual-backups'));
      messages = [];
      revoked = false;
      folder = NativeFolders.android(temporary: () async => root);
      messenger.setMockMethodCallHandler(channel, (call) async {
        messages.add(call.method);
        if (call.method == 'pick') return {'id': id, 'label': 'Test'};
        final args = call.arguments as Map<Object?, Object?>;
        expect(args['id'], id);
        if (call.method == 'prepareWrite') return prepare();
        if (call.method == 'write') {
          expect(args, {'id': id, 'name': name, 'staging': stage});
          expect(await File(path.join(staging.path, stage)).readAsBytes(), [
            30,
            42,
          ]);
          // Kotlin unlinks the descriptor it owns before contacting SAF.
          await File(path.join(staging.path, stage)).delete();
          if (revoked) throw PlatformException(code: 'revoked');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    test('only a staged basename reaches SAF and files are removed even on revoked access', () async {
      final grant = (await folder.pick())!;
      expect(grant.label, 'Test');
      final archive = RecordingArchive()
        ..onExport = (directory, _) async {
          await File(path.join(directory, stage)).writeAsBytes([30, 42]);
          return stage;
        };
      await folder.write(grant.id, name, archive);
      expect(archive.requests.single, (
        directory: path.normalize(await staging.resolveSymbolicLinks()),
        name: name,
        stageForAndroid: true,
      ));
      expect(await staging.list().isEmpty, isTrue);
      revoked = true;
      await expectLater(
        folder.write(grant.id, name, archive),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'revoked'),
        ),
      );
      expect(await staging.list().isEmpty, isTrue);
      await folder.release(grant.id);
      expect(messages, [
        'pick',
        'prepareWrite',
        'write',
        'prepareWrite',
        'write',
        'release',
      ]);
    });

    test('locking during staging discards only the private archive', () async {
      var approved = true;
      final file = File(path.join(staging.path, stage));
      final archive = RecordingArchive()
        ..onExport = (_, _) async {
          await file.writeAsBytes([30, 42]);
          approved = false;
          return stage;
        };
      messenger.setMockMethodCallHandler(channel, (call) async {
        messages.add(call.method);
        if (call.method == 'prepareWrite') return prepare();
        expect(call.method, 'discardStage');
        expect(call.arguments, {'name': name, 'staging': stage});
        await file.delete();
        return null;
      });
      await expectLater(
        folder.write(id, name, archive, stillApproved: () => approved),
        throwsStateError,
      );
      expect(messages, ['prepareWrite', 'discardStage']);
      expect(await file.exists(), isFalse);
    });

    test(
      'an unconfirmed delivery retains its cause without retry or cleanup',
      () async {
        final file = File(path.join(staging.path, stage));
        final archive = RecordingArchive()
          ..onExport = (_, _) async {
            await file.writeAsBytes([30, 42]);
            return stage;
          };
        messenger.setMockMethodCallHandler(channel, (call) async {
          messages.add(call.method);
          if (call.method == 'prepareWrite') return prepare();
          expect(call.method, 'write');
          await file.delete();
          await file.writeAsString('replacement');
          throw PlatformException(
            code: 'backup.unconfirmed',
            message: 'private metadata',
          );
        });
        await expectLater(
          folder.write(id, name, archive),
          throwsA(
            isA<BackupWriteUnconfirmed>()
                .having(
                  (notice) => (notice.cause as PlatformException).code,
                  'platform code',
                  'backup.unconfirmed',
                )
                .having(
                  (notice) => notice.toString(),
                  'diagnostic',
                  isNot(contains('private metadata')),
                ),
          ),
        );
        expect(messages, ['prepareWrite', 'write']);
        expect(archive.requests, hasLength(1));
        expect(await file.readAsString(), 'replacement');
      },
    );

    test(
      'a provider result cannot delete a replacement at the old staging name',
      () async {
        final file = File(path.join(staging.path, stage));
        final archive = RecordingArchive()
          ..onExport = (_, _) async {
            await file.writeAsBytes([30, 42]);
            return stage;
          };
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'prepareWrite') return prepare();
          expect(call.method, 'write');
          await file.delete();
          await file.writeAsString('replacement');
          if (revoked) throw PlatformException(code: 'revoked');
          return null;
        });
        await folder.write(id, name, archive);
        expect(await file.readAsString(), 'replacement');
        await file.delete();
        revoked = true;
        await expectLater(
          folder.write(id, name, archive),
          throwsA(isA<PlatformException>()),
        );
        expect(await file.readAsString(), 'replacement');
      },
    );

    test(
      'a missing Android writer never receives an exported archive',
      () async {
        messenger.setMockMethodCallHandler(channel, null);
        final archive = RecordingArchive()
          ..onExport = (_, _) async {
            await File(path.join(staging.path, stage)).writeAsBytes([30, 42]);
            return stage;
          };
        await expectLater(
          folder.write(id, name, archive),
          throwsA(isA<MissingPluginException>()),
        );
        expect(archive.requests, isEmpty);
        expect(await root.list().isEmpty, isTrue);
      },
    );

    test('the general Android cache is not a backup staging folder', () async {
      final unrelated = File(path.join(root.path, stage));
      await unrelated.writeAsString('another export');
      final archive = RecordingArchive();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'prepareWrite');
        return root.resolveSymbolicLinks();
      });
      await expectLater(folder.write(id, name, archive), throwsStateError);
      expect(archive.requests, isEmpty);
      expect(await unrelated.readAsString(), 'another export');
    });

    test(
      'a mismatched Android cache or revoked grant stops before export',
      () async {
        final archive = RecordingArchive();
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'prepareWrite');
          if (revoked) throw PlatformException(code: 'revoked');
          return path.join(root.path, 'other');
        });
        await expectLater(folder.write(id, name, archive), throwsStateError);
        revoked = true;
        await expectLater(
          folder.write(id, name, archive),
          throwsA(isA<PlatformException>()),
        );
        expect(archive.requests, isEmpty);
      },
    );

    test(
      'staging failures and invalid paths cause no transfer or unsafe cleanup',
      () async {
        await staging.create();
        final unrelated = File(path.join(staging.path, stage));
        await unrelated.writeAsString('another export');
        final failure = StateError('archive failed');
        final archive = RecordingArchive()
          ..onExport = (_, _) async => throw failure;
        await expectLater(
          folder.write(id, name, archive),
          throwsA(same(failure)),
        );
        for (final invalid in <String?>[
          null,
          '',
          unrelated.path,
          './$stage',
          '../$stage',
          '..\\$stage',
          stage.toUpperCase(),
          '$stage\n',
          '.nextreader-0123456789abcdef.tmp',
          '.nextreader-0123456789abcdef0123456789abcdef0.tmp',
        ]) {
          archive.onExport = (_, _) async => invalid;
          await expectLater(folder.write(id, name, archive), throwsStateError);
        }
        expect(messages, isNotEmpty);
        expect(messages, everyElement('prepareWrite'));
        expect(await unrelated.readAsString(), 'another export');
      },
    );
  });
}
