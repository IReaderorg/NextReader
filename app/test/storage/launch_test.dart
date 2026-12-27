import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/more/presentation/more_page.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/storage/data/device_setup.dart';
import 'package:nextreader/features/storage/domain/destination.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'storage_test.dart' show FakeDriver;

class _Library extends PreviewLibrary implements BackupArchive {
  int byteExports = 0;
  int manualExports = 0;
  bool denied = false;
  final folders = <String>[];

  // The concrete library still offers this API for other export clients.
  Future<Uint8List> backupBytes() async {
    byteExports++;
    return Uint8List.fromList([3, 4, 5]);
  }

  @override
  Future<String?> backupToFolder({
    required String directory,
    required String name,
    required bool stageForAndroid,
    bool Function()? stillApproved,
  }) async {
    folders.add(directory);
    if (denied) throw StateError('sensitive-folder-path');
    return null;
  }

  @override
  Future<bool> backup({bool Function()? stillApproved}) async {
    manualExports++;
    return true;
  }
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
      await tester.tap(
        find.descendant(
          of: find.byType(ReaderNavigation),
          matching: find.byIcon(ReaderTab.more.icon),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MorePage), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Backup and restore'),
        200,
        scrollable: find.descendant(
          of: find.byType(MorePage),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tap('Backup and restore');
      expect(find.text('My backups'), findsOneWidget);
      await tap('Create Backup');
      expect(library.byteExports, 0);
      expect(library.manualExports, 0);
      expect(library.folders, ['content://tree/123']);
      expect(find.text('Backup saved.'), findsOneWidget);
      expect(
        driver.writes.single,
        startsWith('content://tree/123/NextReader-'),
      );
      library.denied = true;
      await tap('Create Backup');
      expect(find.textContaining('Couldn’t save the backup.'), findsOneWidget);
      expect(find.textContaining('sensitive-folder-path'), findsNothing);
      expect(library.manualExports, 0);
      expect(driver.releases, isEmpty);
      await tap('Save backup as…');
      expect(library.manualExports, 1);
      expect(library.folders, ['content://tree/123', 'content://tree/123']);
      expect(library.byteExports, 0);
      await tap('Backup folder');
      await tap('Use App Storage Instead');
      expect(driver.releases, ['content://tree/123']);
      expect(find.text('My backups'), findsNothing);
      await tap('Create Backup');
      expect(library.manualExports, 2);
    },
  );
}
