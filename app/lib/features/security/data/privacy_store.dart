import 'dart:convert';

import '../../../platform/domain/secure_vault.dart';
import '../domain/app_lock.dart';

final class PrivacyStore implements PrivacyRepository {
  const PrivacyStore(this._vault, {this.revokeBackups});
  final SecureVault _vault;
  final Future<void> Function()? revokeBackups;
  static const _key = 'nextreader.privacy.v1';
  @override
  Future<PrivacyProfile> load() async {
    final PrivacyProfile profile;
    try {
      profile = await _read();
    } catch (_) {
      await revokeBackups?.call();
      rethrow;
    }
    if (profile.protected) await revokeBackups?.call();
    return profile;
  }

  Future<PrivacyProfile> _read() async {
    final raw = await LockFailure.guard(
      LockOperation.readVault,
      () => _vault.read(_key),
    );
    if (raw == null) return const PrivacyProfile();
    const invalid = FormatException('Cannot read local lock settings.');
    if (raw.length > 2048) throw invalid;
    final Object? value;
    try {
      value = jsonDecode(raw);
    } on FormatException {
      // A decoder exception may embed a fragment of the private record.
      throw invalid;
    }
    if (value is! Map<String, dynamic> || value['version'] != 1) throw invalid;
    final device = value['device'];
    final covers = value['covers'];
    final adult = value.containsKey('adultLock') ? value['adultLock'] : false;
    final secure = value['secure'];
    final delay = value['timeout'];
    final timeout = LockDelay.values.where((d) => d.name == delay).firstOrNull;
    if (device is! bool ||
        covers is! bool ||
        adult is! bool ||
        secure is! bool ||
        timeout == null) {
      throw invalid;
    }
    final kind = value['kind'];
    final hash = value['verifier'];
    LocalCredential? credential;
    if (kind == 'off') {
      if (hash != null || device || adult) throw invalid;
    } else {
      final type = SecretKind.values.where((t) => t.name == kind).firstOrNull;
      if (type == null ||
          hash is! String ||
          hash.isEmpty ||
          hash.length > 256) {
        throw invalid;
      }
      credential = (kind: type, verifier: hash);
    }
    return PrivacyProfile(
      credential: credential,
      deviceUnlock: device,
      adultLock: adult,
      hideCovers: covers,
      secureScreen: secure,
      delay: timeout,
    );
  }

  @override
  Future<void> save(PrivacyProfile profile) =>
      LockFailure.guard(LockOperation.writeVault, () async {
        // Revoke first. Even a failed or interrupted credential save must
        // never leave an older backup grant running.
        if (profile.protected) await revokeBackups?.call();
        await _vault.replace(
          _key,
          jsonEncode({
            'version': 1,
            'kind': profile.credential?.kind.name ?? 'off',
            'verifier': profile.credential?.verifier,
            'timeout': profile.delay.name,
            'device': profile.deviceUnlock,
            'adultLock': profile.adultLock,
            'covers': profile.hideCovers,
            'secure': profile.secureScreen,
          }),
        );
      });
}
