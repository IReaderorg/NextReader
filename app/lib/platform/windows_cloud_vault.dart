import '../bridge/api_client_io.dart' as api;
import '../bridge/engine_io.dart';
import '../bridge/platform_paths_io.dart';
import 'domain/secure_vault.dart';

/// Windows desktop and the web server use the same device-encrypted rows.
final class WindowsCloudVault implements ImportingVault {
  WindowsCloudVault({this.database});

  final String? database;

  Future<String> get _db async {
    await ensureEngine();
    return database ?? await libraryDatabasePath();
  }

  @override
  Future<String?> read(String key) async =>
      api.cloudCredentialRead(db: await _db, key: key);

  @override
  Future<void> replace(String key, String? value) async =>
      api.cloudCredentialReplace(db: await _db, key: key, value: value);

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async => api.cloudReplaceIfUnchanged(
    db: await _db,
    key: key,
    expected: expected,
    value: value,
  );

  @override
  Future<void> importLegacy(String key, String value) async =>
      api.importCloudCredential(db: await _db, key: key, value: value);
}
