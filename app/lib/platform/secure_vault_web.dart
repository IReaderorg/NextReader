import '../bridge/http/http_api.dart' as http_api;
import 'domain/secure_vault.dart';
import 'vault_operations.dart';

/// Server-backed vault used by the web UI when talking to `nextreader-server`.
final class PlatformVault implements SecureVault {
  PlatformVault(this._namespace);

  final String _namespace;

  @override
  Future<String?> read(String key) => runVaultOperation(
    () => http_api.vaultRead(namespace: _namespace, key: key),
  );

  @override
  Future<void> replace(String key, String? value) => runVaultOperation(
    () => http_api.vaultReplace(namespace: _namespace, key: key, value: value),
  );
}
