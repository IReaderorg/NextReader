import '../bridge/http/http_api.dart' as http_api;
import 'domain/secure_vault.dart';

/// Server-backed vault used by the web UI when talking to `nextreader-server`.
final class PlatformVault implements ConditionalVault {
  PlatformVault(this._namespace);

  final String _namespace;
  static Future<void>? _tail;

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail?.then((_) => task()) ?? Future.sync(task);
    final pending = result.then<void>((_) {}, onError: (Object _) {});
    _tail = pending;
    pending.then((_) {
      if (identical(_tail, pending)) _tail = null;
    });
    return result;
  }

  @override
  Future<String?> read(String key) =>
      _serial(() => http_api.vaultRead(namespace: _namespace, key: key));

  @override
  Future<void> replace(String key, String? value) => _serial(
    () => http_api.vaultReplace(namespace: _namespace, key: key, value: value),
  );

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) => _serial(() {
    if (_namespace != 'nextreader_cloud') {
      throw UnsupportedError('Only cloud sessions can be refreshed.');
    }
    return http_api.cloudReplaceIfUnchanged(
      key: key,
      expected: expected,
      value: value,
    );
  });
}
