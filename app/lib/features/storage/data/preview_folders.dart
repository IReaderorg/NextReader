import 'package:shared_preferences/shared_preferences.dart';

import '../../../bridge/http/http_api.dart' as http_api;
import '../domain/destination.dart';
import 'device_setup.dart';

/// Server-backed backup destination for `nextreader-server` web mode.
BackupDestination createStorage(SharedPreferences preferences) =>
    DeviceSetup(preferences, const ServerFolders());

final class ServerFolders implements FolderDriver {
  const ServerFolders();

  @override
  bool get supported => true;

  @override
  Future<FolderGrant?> pick() => http_api.storageBackupDir();

  @override
  Future<void> release(String id) async {}

  @override
  Future<void> write(String id, String name, BackupArchive archive) async {
    // Older grants may contain the server's original filesystem path.
    // The active server always chooses its own destination.
    final stage = await archive.backupToFolder(
      directory: '',
      name: name,
      stageForAndroid: false,
    );
    if (stage != null) throw StateError('Unexpected staged backup.');
  }
}
