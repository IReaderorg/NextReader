import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart' show ensureEngine, useTestStores;
import '../domain/app_updates.dart';

final class EngineAppUpdates implements AppUpdates {
  const EngineAppUpdates();

  @override
  Future<StableRelease> check(
    String installed, {
    required bool approved,
  }) async {
    if (!approved || useTestStores) throw ReleaseIssue.consent;
    try {
      await ensureEngine();
      final result = await api.checkAppUpdate(
        currentVersion: installed,
        approved: approved,
      );
      return (
        version: result.version,
        notes: result.notes,
        updateAvailable: result.updateAvailable,
      );
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'update.consent' => ReleaseIssue.consent,
        'update.version' => ReleaseIssue.version,
        'update.missing' => ReleaseIssue.missing,
        'update.limited' => ReleaseIssue.limited,
        'update.response' => ReleaseIssue.response,
        _ => ReleaseIssue.network,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }
}
