import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/device_setup.dart';
import 'package:nextreader/features/storage/data/preview_folders.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RecordingArchive implements BackupArchive {
  final requests = <({String directory, String name, bool stageForAndroid})>[];
  Future<String?> Function(String directory, String name)? onExport;

  @override
  Future<String?> backupToFolder({
    required String directory,
    required String name,
    required bool stageForAndroid,
    bool Function()? stillApproved,
  }) async {
    requests.add((
      directory: directory,
      name: name,
      stageForAndroid: stageForAndroid,
    ));
    if (onExport == null) return null;
    return onExport!(directory, name);
  }
}

class FakeDriver implements FolderDriver {
  @override
  bool get supported => true;
  FolderGrant? next;
  final releases = <String>[];
  final writes = <String>[];
  @override
  Future<FolderGrant?> pick() async => next;
  @override
  Future<void> release(String id) async => releases.add(id);
  @override
  Future<void> write(
    String id,
    String name,
    BackupArchive archive, {
    bool Function()? stillApproved,
  }) async {
    await archive.backupToFolder(
      directory: id,
      name: name,
      stageForAndroid: false,
      stillApproved: stillApproved,
    );
    writes.add('$id/$name');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('folder changes respect cancellation and setup survives a restart without enabling unavailable services', () async {
    final store = await SharedPreferences.getInstance();
    final driver = FakeDriver();
    final repo = DeviceSetup(store, driver);
    expect(repo.completed, isFalse);
    expect(repo.label, isNull);
    expect(repo.canSync, isFalse);
    expect(repo.canShareTranslations, isFalse);
    driver.next = (id: 'content://reader/tree/one', label: 'Backups');
    expect(await repo.chooseFolder(), 'Backups');
    expect(DeviceSetup(store, driver).completed, isFalse);
    driver.next = null;
    expect(await repo.chooseFolder(), isNull);
    expect(repo.label, 'Backups');
    expect(driver.releases, isEmpty);
    await repo.complete(cloudSync: true, shareTranslations: true);
    await store.reload();
    final reopened = DeviceSetup(store, driver);
    expect(reopened.completed, isTrue);
    expect(reopened.label, 'Backups');
    expect(reopened.cloudSync, isFalse);
    expect(reopened.shareTranslations, isFalse);
    final archive = RecordingArchive();
    await reopened.write(archive);
    expect(archive.requests.single.directory, 'content://reader/tree/one');
    expect(
      driver.writes.single,
      matches(RegExp(r'^content://reader/tree/one/NextReader-[0-9T-]+\.nrb$')),
    );
    driver.next = (id: 'content://reader/tree/two', label: 'Library');
    await reopened.chooseFolder();
    await reopened.chooseFolder();
    expect(driver.releases, ['content://reader/tree/one']);
    await reopened.useAppStorage();
    expect(driver.releases.last, 'content://reader/tree/two');
    expect(DeviceSetup(store, driver).label, isNull);
    expect(DeviceSetup(store, driver).completed, isTrue);
    await expectLater(reopened.write(archive), throwsStateError);
    expect(archive.requests, hasLength(1));
  });

  test('the original grant stays locked through export and a failed export remains retryable', () async {
    final prefs = await SharedPreferences.getInstance();
    final driver = FakeDriver()..next = (id: 'first', label: 'First');
    final setup = DeviceSetup(prefs, driver);
    await setup.chooseFolder();
    final pending = Completer<String?>();
    final archive = RecordingArchive()..onExport = (_, _) => pending.future;
    final saving = setup.write(archive);
    expect(archive.requests.single.directory, 'first');
    driver.next = (id: 'next', label: 'Next');
    await expectLater(setup.chooseFolder(), throwsStateError);
    await expectLater(setup.useAppStorage(), throwsStateError);
    await expectLater(setup.write(archive), throwsStateError);
    expect(driver.releases, isEmpty);
    expect(archive.requests, hasLength(1));
    final failure = StateError('permission revoked');
    final rejected = expectLater(saving, throwsA(same(failure)));
    pending.completeError(failure);
    await rejected;
    expect(setup.label, 'First');
    expect(driver.writes, isEmpty);
    archive.onExport = null;
    await setup.write(archive);
    expect(archive.requests.last.directory, 'first');
    await setup.chooseFolder();
    expect(driver.releases, ['first']);
    expect(setup.label, 'Next');
  });

  test(
    'browser export leaves the actual destination with the server',
    () async {
      const folders = ServerFolders();
      const name = 'NextReader-2026-12-17T234512123456.nrb';
      const legacy = '/legacy/private/location';
      final archive = RecordingArchive();
      await folders.write(legacy, name, archive);
      expect(archive.requests.single, (
        directory: '',
        name: name,
        stageForAndroid: false,
      ));
      archive.onExport = (_, _) async => 'unexpected-stage';
      await expectLater(folders.write(legacy, name, archive), throwsStateError);
    },
  );
}
