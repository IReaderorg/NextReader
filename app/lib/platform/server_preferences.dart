import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

export 'server_preferences_web.dart'
    if (dart.library.io) 'server_preferences_io.dart';

/// Delete a related set in one SQLite operation on both transports. The
/// legacy SharedPreferences object caches values, including legacy fallbacks.
Future<void> removePreferenceKeys(
  SharedPreferences store,
  Set<String> keys,
) async {
  if (keys.isEmpty) return;
  if (!identical(store, await SharedPreferences.getInstance())) {
    throw StateError('The preferences store changed.');
  }
  const prefix = 'flutter.';
  final removed = await SharedPreferencesStorePlatform.instance
      .clearWithParameters(
        ClearParameters(
          filter: PreferencesFilter(
            prefix: prefix,
            allowList: {for (final key in keys) '$prefix$key'},
          ),
        ),
      );
  if (!removed) throw StateError('Could not reset preferences.');
  await store.reload();
}
