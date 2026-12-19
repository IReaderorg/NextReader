import '../bridge/api_client_io.dart' as api;
import '../bridge/engine.dart';
import 'domain/secure_vault.dart';

/// Windows desktop and the web server use the same device-encrypted rows.
final class WindowsCloudVault implements ImportingVault {
  WindowsCloudVault({String? database}) : _database = EngineDatabase(database);
  final EngineDatabase _database;

  @override
  Future<String?> read(String key) async =>
      api.cloudCredentialRead(db: await _database.path, key: key);

  @override
  Future<void> replace(String key, String? value) async => api
      .cloudCredentialReplace(db: await _database.path, key: key, value: value);

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async => api.cloudReplaceIfUnchanged(
    db: await _database.path,
    key: key,
    expected: expected,
    value: value,
  );

  @override
  Future<void> importLegacy(String key, String value) async => api
      .importCloudCredential(db: await _database.path, key: key, value: value);
}
