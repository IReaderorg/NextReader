import 'package:shared_preferences/shared_preferences.dart';

import '../domain/registry.dart';
import '../domain/source.dart';

class VisibilityPreferences implements SourceVisibilityStore {
  static const _adultKey = 'sources.showAdult.v1';

  @override
  Future<bool> loadShowAdult() async =>
      (await SharedPreferences.getInstance()).get(_adultKey) == true;

  @override
  Future<void> saveShowAdult(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (await prefs.setBool(_adultKey, value)) return;
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
    await prefs.reload();
    throw const SourceFailure('Could not save source visibility.');
  }
}
