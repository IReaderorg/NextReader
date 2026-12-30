import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'domain/secure_vault.dart';
import 'vault_operations.dart';

/// The Windows plugin shares one encrypted map between clients. Keep all
/// operations ordered, even when a tracker and the app lock save together.
final class PlatformVault implements ConditionalVault {
  PlatformVault(String namespace)
    : _storage = FlutterSecureStorage(
        iOptions: IOSOptions(
          accountName: namespace,
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
        aOptions: AndroidOptions(
          storageNamespace: namespace,
          resetOnError: false,
        ),
      );
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) =>
      runVaultOperation(() => _storage.read(key: key));
  @override
  Future<void> replace(String key, String? value) =>
      runVaultOperation(() => _replace(key, value));

  Future<void> _replace(String key, String? value) => value == null
      ? _storage.delete(key: key)
      : _storage.write(key: key, value: value);

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) => runVaultOperation(() async {
    if (await _storage.read(key: key) != expected) return false;
    await _replace(key, value);
    return true;
  });
}
