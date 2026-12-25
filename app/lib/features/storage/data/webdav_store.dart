import '../../../bridge/engine.dart';
import '../../../bridge/native_library.dart' show mapBackupReport;
import '../../../bridge/protected_providers.dart' as protected;
import '../../../platform/backup_schedule.dart';
import '../../library/domain/library.dart';
import '../domain/webdav.dart';

class EngineWebDavStore implements WebDavStore {
  const EngineWebDavStore();

  @override
  Future<String> destination(String input, {required bool upload}) async {
    try {
      await EngineDatabase().path;
      return upload
          ? await protected.webdavTarget(folder: input)
          : await protected.webdavSource(url: input);
    } catch (_) {
      throw WebDavIssue.invalid;
    }
  }

  @override
  Future<void> transfer({
    required String url,
    required String username,
    required String password,
    required bool approved,
    required bool upload,
    required Future<bool> Function(BackupReport) approveRestore,
    required void Function() restored,
  }) async {
    try {
      final db = await EngineDatabase().path;
      if (upload) {
        await protected.webdavUpload(
          db: db,
          url: url,
          username: username,
          password: password,
          approved: approved,
        );
        return;
      }
      final preview = await protected.webdavPreview(
        db: db,
        url: url,
        username: username,
        password: password,
        approved: approved,
      );
      var consumed = false;
      try {
        if (!await approveRestore(mapBackupReport(preview.report))) return;
        await platformBackupSchedule.duringRestore(() async {
          await protected.webdavFinish(
            db: db,
            previewId: preview.previewId,
            apply: true,
          );
          consumed = true;
        });
        restored();
      } finally {
        if (!consumed) {
          try {
            await protected.webdavFinish(
              db: db,
              previewId: preview.previewId,
              apply: false,
            );
          } catch (_) {
            // Failed apply also consumes the single-use preview.
          }
        }
      }
    } catch (error) {
      final code = error.toString();
      if (code.contains('webdav.uncertain')) throw WebDavIssue.uncertain;
      if (code.contains('webdav.expired')) throw WebDavIssue.expired;
      if (code.contains('webdav.busy')) throw WebDavIssue.busy;
      if (code.contains('webdav.invalid')) throw WebDavIssue.invalid;
      throw WebDavIssue.failed;
    }
  }
}
