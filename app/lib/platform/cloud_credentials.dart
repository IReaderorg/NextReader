import 'domain/secure_vault.dart';
import 'secure_vault.dart';

const driveCredentialKey = 'storage.googleDriveTokens.v1';
const supabaseCredentialKey = 'community.supabaseSession.v1';
const cloudCredentialKeys = [driveCredentialKey, supabaseCredentialKey];

CloudVault cloudVault = CloudVault(PlatformVault('nextreader_cloud'));

/// A locked platform keystore must not prevent opening the offline reader.
/// Retry incomplete imports before any cloud access, including sign-out, so
/// an old token cannot be restored over a newer session or after deletion.
final class CloudVault implements ConditionalVault {
  CloudVault(this._vault);
  final ConditionalVault _vault;
  final _pending = <Future<void> Function(SecureVault)>[];
  Future<void>? _running;

  Future<void> upgrade(Future<void> Function(SecureVault) migrate) async {
    _pending.add(migrate);
    try {
      await retryPending();
    } catch (_) {
      // Preserve the original store. Cloud access will retry and surface errors.
    }
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      await _pending.first(_vault);
      _pending.removeAt(0);
    }
  }

  /// Complete queued vault transfers before marking the OS store imported.
  Future<void> retryPending() async {
    while (_pending.isNotEmpty) {
      final current = _running ??= _drain();
      try {
        await current;
      } finally {
        if (identical(_running, current)) _running = null;
      }
    }
  }

  @override
  Future<String?> read(String key) async {
    await retryPending();
    return _vault.read(key);
  }

  @override
  Future<void> replace(String key, String? value) async {
    await retryPending();
    await _vault.replace(key, value);
  }

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async {
    await retryPending();
    return _vault.replaceIfUnchanged(key, expected, value);
  }
}

bool isCloudCredential(String key) =>
    cloudCredentialKeys.contains(key) ||
    (key.startsWith('flutter.') &&
        cloudCredentialKeys.contains(key.substring(8)));

/// Import secrets from the native SQLite and pre-SQLite stores, in that order.
/// Existing vault entries always win, including on an interrupted upgrade.
Future<void> importCloudCredentials({
  required SecureVault vault,
  required Map<String, Object> values,
  required Future<void> Function(String) remove,
  bool superseded = false,
}) async {
  for (final key in cloudCredentialKeys) {
    for (final oldKey in ['flutter.$key', key]) {
      final old = values[oldKey];
      if (old == null) continue;
      // Before this upgrade, signing out removed the active SQLite entry
      // but could leave an obsolete OS preference with the same key.
      if (superseded) {
        await remove(oldKey);
        continue;
      }
      if (old is! String) {
        throw const FormatException('Invalid saved credential.');
      }
      if (old.isNotEmpty && vault is ImportingVault) {
        await vault.importLegacy(key, old);
      } else if (old.isNotEmpty && await vault.read(key) == null) {
        await vault.replace(key, old);
        if (await vault.read(key) != old) {
          throw StateError('Unable to verify the saved credential.');
        }
      }
      await remove(oldKey);
    }
  }
}
