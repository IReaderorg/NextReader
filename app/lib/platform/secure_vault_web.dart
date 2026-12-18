import '../bridge/http/http_api.dart' as http_api;
import 'domain/secure_vault.dart';

/// Server-backed vault used by the web UI when talking to `nextreader-server`.
final class PlatformVault implements SecureVault {
  PlatformVault(this._namespace);

  final String _namespace;
  static Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<String?> read(String key) =>
      _serial(() => http_api.vaultRead(namespace: _namespace, key: key));

  @override
  Future<void> replace(String key, String? value) => _serial(
    () => http_api.vaultReplace(namespace: _namespace, key: key, value: value),
  );
}
