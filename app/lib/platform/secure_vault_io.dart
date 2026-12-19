import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'domain/secure_vault.dart';

/// The Windows plugin shares one encrypted map between clients. Keep all
/// operations ordered, even when a tracker and the app lock save together.
final class PlatformVault implements ConditionalVault {
  PlatformVault(String namespace)
    : _storage = FlutterSecureStorage(
        aOptions: AndroidOptions(
          storageNamespace: namespace,
          resetOnError: false,
        ),
      );
  final FlutterSecureStorage _storage;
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
  Future<String?> read(String key) => _serial(() => _storage.read(key: key));
  @override
  Future<void> replace(String key, String? value) =>
      _serial(() => _replace(key, value));

  Future<void> _replace(String key, String? value) => value == null
      ? _storage.delete(key: key)
      : _storage.write(key: key, value: value);

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) => _serial(() async {
    if (await _storage.read(key: key) != expected) return false;
    await _replace(key, value);
    return true;
  });
}
