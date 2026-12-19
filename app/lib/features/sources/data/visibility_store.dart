import 'package:shared_preferences/shared_preferences.dart';

import '../domain/registry.dart';
import '../domain/source.dart';

class VisibilityPreferences implements SourceVisibilityStore {
  static const _adultKey = 'sources.showAdult.v1';

  @override
  Future<bool> loadShowAdult() async {
    try {
      return (await SharedPreferences.getInstance()).get(_adultKey) == true;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.visibility,
          operation: SourceOperation.visibility,
          cause: error,
        ),
        stack,
      );
    }
  }

  @override
  Future<void> saveShowAdult(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        if (await prefs.setBool(_adultKey, value)) return;
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
      await prefs.reload();
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.visibility,
          operation: SourceOperation.visibility,
          cause: error,
        ),
        stack,
      );
    }
    throw const SourceFailure(
      SourceIssue.visibility,
      operation: SourceOperation.visibility,
    );
  }
}
