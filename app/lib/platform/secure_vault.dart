import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'domain/secure_vault.dart';

/// The Windows plugin shares one encrypted map between clients. Keep all
/// operations ordered, even when a tracker and the app lock save together.
final class PlatformVault implements SecureVault {
  PlatformVault(String namespace)
    : _storage = FlutterSecureStorage(
        aOptions: AndroidOptions(
          storageNamespace: namespace,
          resetOnError: false,
        ),
      );
  final FlutterSecureStorage _storage;
  static Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<String?> read(String key) => _serial(() => _storage.read(key: key));
  @override
  Future<void> replace(String key, String? value) => _serial(
    () => value == null
        ? _storage.delete(key: key)
        : _storage.write(key: key, value: value),
  );
}
