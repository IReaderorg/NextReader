import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/device_setup.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  Future<void> write(String id, String name, Uint8List data) async =>
      writes.add('$id/$name:${data.length}');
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
    await reopened.write(Uint8List.fromList([1, 2, 3]));
    expect(
      driver.writes.single,
      matches(
        RegExp(r'^content://reader/tree/one/NextReader-[0-9T-]+\.nrb:3$'),
      ),
    );
    driver.next = (id: 'content://reader/tree/two', label: 'Library');
    await reopened.chooseFolder();
    await reopened.chooseFolder();
    expect(driver.releases, ['content://reader/tree/one']);
    await reopened.useAppStorage();
    expect(driver.releases.last, 'content://reader/tree/two');
    expect(DeviceSetup(store, driver).label, isNull);
    expect(DeviceSetup(store, driver).completed, isTrue);
    await expectLater(reopened.write(Uint8List(8)), throwsStateError);
  });
}
