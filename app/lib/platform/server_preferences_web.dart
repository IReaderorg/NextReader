import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../bridge/http/http_api.dart' as http_api;

/// Registers the server-backed preferences store so all Flutter settings,
/// onboarding, repositories, download queue, and translation rules persist
/// on the Windows `nextreader-server` (`<data-dir>/preferences.json`) instead
/// of browser-only localStorage.
void configureServerPreferences() {
  SharedPreferencesStorePlatform.instance = ServerPreferencesStore();
}

final class ServerPreferencesStore extends SharedPreferencesStorePlatform {
  static const _defaultPrefix = 'flutter.';

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  @Deprecated('Use getAllWithParameters instead')
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final all = await http_api.prefsGetAll();
    final filter = parameters.filter;
    final allow = filter.allowList;
    return {
      for (final entry in all.entries)
        if (entry.key.startsWith(filter.prefix) &&
            (allow == null || allow.contains(entry.key)))
          entry.key: entry.value,
    };
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await http_api.prefsSet(key: key, valueType: valueType, value: value);
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    await http_api.prefsRemove(key: key);
    return true;
  }

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  @Deprecated('Use clearWithParameters instead')
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final filter = parameters.filter;
    await http_api.prefsClear(
      prefix: filter.prefix,
      allowList: filter.allowList,
    );
    return true;
  }
}
