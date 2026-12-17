import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/storage/data/device_setup.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'storage_test.dart' show FakeDriver;

class _Library extends PreviewLibrary implements BackupArchive {
  @override
  Future<Uint8List> backupBytes() async => Uint8List.fromList([3, 4, 5]);
}

void main() {
  testWidgets(
    'setup gates the library on first launch and backs up to the chosen folder after restart',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final driver = FakeDriver()
        ..next = (id: 'content://tree/123', label: 'My backups');
      final library = _Library();
      Future<void> tap(String label) async {
        final item = find.text(label).last;
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      Future<void> start() async {
        await tester.pumpWidget(
          NextReader(
            library: library,
            preferences: prefs,
            storage: DeviceSetup(prefs, driver),
          ),
        );
        await tester.pumpAndSettle();
      }

      await start();
      expect(find.text('More'), findsNothing);
      await tap('Get Started');
      await tap('Select Folder');
      await tap('Complete Setup');
      expect(find.text('More'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      await start();
      expect(find.text('Get Started'), findsNothing);
      await tap('More');
      await tap('Backup and restore');
      expect(find.text('My backups'), findsOneWidget);
      await tap('Create Backup');
      expect(
        driver.writes.single,
        startsWith('content://tree/123/NextReader-'),
      );
      await tap('Backup folder');
      await tap('Use App Storage Instead');
      expect(driver.releases, ['content://tree/123']);
      expect(find.text('My backups'), findsNothing);
    },
  );
}
