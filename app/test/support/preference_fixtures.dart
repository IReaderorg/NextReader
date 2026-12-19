import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

class FakeLegacyPreferences extends InMemorySharedPreferencesStore {
  FakeLegacyPreferences(super.data) : super.withData();

  int reads = 0;
  bool available = true;
  bool allowRemove = true;

  @override
  Future<bool> remove(String key) async =>
      allowRemove && await super.remove(key);

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    reads++;
    if (!available) throw StateError('OS preferences unavailable');
    return super.getAllWithParameters(parameters);
  }
}

class FakeCredentialVault implements ConditionalVault, ImportingVault {
  @override
  Future<void> importLegacy(String key, String value) async {
    if (locked) throw StateError('Device locked');
    entries.putIfAbsent(key, () => value);
  }

  final entries = <String, String>{};
  bool locked = false;

  @override
  Future<String?> read(String key) async {
    if (locked) throw StateError('Device locked');
    return entries[key];
  }

  @override
  Future<void> replace(String key, String? value) async {
    if (value == null) {
      entries.remove(key);
    } else {
      entries[key] = value;
    }
  }

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async {
    if (entries[key] != expected) return false;
    await replace(key, value);
    return true;
  }
}
