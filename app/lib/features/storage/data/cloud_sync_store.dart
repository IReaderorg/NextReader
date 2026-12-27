import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/native_library.dart' show mapBackupReport;
import '../../../bridge/wire.dart' as wire;
import '../../../platform/backup_schedule.dart';
import '../../../platform/engine_vault.dart' show prepareCloudAccess;
import '../../../shared/data/external_browser.dart';
import '../../library/domain/library.dart';
import '../domain/cloud_sync.dart';
import '../domain/sync_config.dart';

enum _Access { local, bestEffort, secure }

/// All persisted state, credential access and network transfers belong to
/// the engine. Flutter supplies user input and approval for a specific preview.
final class EngineCloudSyncStore
    implements CloudSyncStore, ReviewedDriveBackups {
  EngineCloudSyncStore({String? database})
    : _database = EngineDatabase(database);

  final EngineDatabase _database;

  Future<T> _run<T>(
    Future<T> Function(String db) operation, {
    _Access access = _Access.secure,
  }) async {
    try {
      final db = await _database.path;
      if (access != _Access.local) {
        try {
          await prepareCloudAccess(db);
        } catch (_, stack) {
          if (access == _Access.secure) {
            Error.throwWithStackTrace(
              const CloudException(CloudIssue.storage),
              stack,
            );
          }
          // Local sync settings remain readable while the vault is locked.
        }
      }
      return await operation(db);
    } on CloudException {
      rethrow;
    } catch (error, stack) {
      // Never retain a provider response, callback, URL or key in diagnostics.
      final code = error.toString();
      final issue = switch (code) {
        'cloud.unavailable' => CloudIssue.chapterUnavailable,
        'service.timeout' => CloudIssue.network,
        'drive.response' => CloudIssue.remote,
        _
            when code.startsWith('cloud.') ||
                code.startsWith('drive.') ||
                code.startsWith('service.') =>
          CloudIssue.values.asNameMap()[code.substring(code.indexOf('.') + 1)],
        _ => null,
      };
      Error.throwWithStackTrace(
        CloudException(issue ?? CloudIssue.unknown),
        stack,
      );
    }
  }

  Future<CloudSyncState> _change(
    Future<wire.CloudSyncState> Function(String db) run, {
    _Access access = _Access.secure,
  }) => _run((db) async => _state(await run(db)), access: access);

  CloudSyncState _state(wire.CloudSyncState value) {
    final report = value.report;
    final drive = value.drive;
    return CloudSyncState(
      revision: value.revision,
      strategy: CloudStrategy.values.byName(value.strategy.name),
      lastSyncedAtMs: value.lastSyncedAtMs,
      report: report == null
          ? null
          : (
              operation: switch (report.operation) {
                wire.CloudOperation.queue => CloudOperation.queue,
                wire.CloudOperation.library_ => CloudOperation.library,
                wire.CloudOperation.keptLocal => CloudOperation.keptLocal,
                wire.CloudOperation.keptRemote => CloudOperation.keptRemote,
              },
              pushed: report.pushed,
              pulled: report.pulled,
              failed: report.failed,
            ),
      queue: List.unmodifiable([
        for (final item in value.queue)
          CloudMutation(
            kind: CloudEntity.values.byName(item.kind.name),
            title: item.title,
            chapter: item.chapter,
            progress: item.progress,
            bookCount: item.bookCount,
            attempts: item.attempts,
            failure: item.failure == null
                ? null
                : CloudFailure.values.byName(item.failure!.name),
          ),
      ]),
      conflicts: List.unmodifiable([
        for (final conflict in value.conflicts)
          (
            id: conflict.id,
            kind: CloudEntity.values.byName(conflict.kind.name),
            title: conflict.title,
            local: (
              chapter: conflict.localChapter,
              progress: conflict.localProgress,
              updatedAtMs: conflict.localUpdatedAtMs,
            ),
            remote: (
              chapter: conflict.remoteChapter,
              progress: conflict.remoteProgress,
              updatedAtMs: conflict.remoteUpdatedAtMs,
            ),
          ),
      ]),
      devices: List.unmodifiable([
        for (final device in value.devices)
          (
            id: device.id,
            name: device.name,
            platform: device.platform,
            fingerprint: device.fingerprint,
            isCurrent: device.isCurrent,
            revoked: device.revoked,
          ),
      ]),
      drive: CloudDrive(
        clientId: drive.clientId,
        accountLabel: drive.accountLabel,
        connected: drive.connected,
        pending: drive.pending,
        hasAccessToken: drive.hasAccessToken,
        hasRefreshToken: drive.hasRefreshToken,
      ),
    );
  }

  @override
  Future<CloudSyncState> load() => _change(
    (db) => api.cloudLoad(
      db: db,
      platform: kIsWeb ? 'web' : defaultTargetPlatform.name,
    ),
    access: _Access.bestEffort,
  );

  @override
  Future<int> recoveryRevision() =>
      _run((db) => api.cloudRevision(db: db), access: _Access.local);

  @override
  Future<CloudSyncState> reset(int revision) => _change(
    (db) => api.cloudReset(db: db, revision: revision),
    access: _Access.local,
  );

  @override
  Future<CloudSyncState> enqueueSnapshot(int revision) =>
      _change((db) => api.cloudEnqueueSnapshot(db: db, revision: revision));

  @override
  Future<CloudSyncState> setStrategy(int revision, CloudStrategy strategy) =>
      _change(
        (db) => api.cloudSetStrategy(
          db: db,
          revision: revision,
          strategy: wire.CloudStrategy.values.byName(strategy.name),
        ),
        access: _Access.local,
      );

  @override
  Future<CloudSyncState> resolve(int revision, String id, CloudChoice choice) =>
      _change(
        (db) => api.cloudResolve(
          db: db,
          revision: revision,
          id: id,
          choice: wire.CloudChoice.values.byName(choice.name),
        ),
        access: _Access.local,
      );

  @override
  Future<CloudSyncState> syncQueue(int revision, SyncConfig config) => _change(
    (db) => api.cloudSyncConfiguredQueue(
      db: db,
      revision: revision,
      configRevision: config.revision,
      approvedUrl: config.readingUrl ?? '',
    ),
  );

  @override
  Future<CloudSyncState> syncLibrary(
    int revision,
    SyncConfig config, {
    required bool includeManifest,
  }) => _change(
    (db) => api.cloudSyncConfiguredLibrary(
      db: db,
      revision: revision,
      configRevision: config.revision,
      approvedUrl: config.libraryUrl ?? '',
      includeManifest: includeManifest,
    ),
  );

  @override
  Future<CloudSyncState> registerDevice(
    int revision,
    String name,
    String platform,
  ) => _change(
    (db) => api.cloudRegisterDevice(
      db: db,
      revision: revision,
      name: name,
      platform: platform,
    ),
    access: _Access.local,
  );

  @override
  Future<CloudSyncState> renameDevice(int revision, String id, String name) =>
      _change(
        (db) => api.cloudRenameDevice(
          db: db,
          revision: revision,
          id: id,
          name: name,
        ),
        access: _Access.local,
      );

  @override
  Future<CloudSyncState> revokeDevice(int revision, String id) => _change(
    (db) => api.cloudRevokeDevice(db: db, revision: revision, id: id),
    access: _Access.local,
  );

  @override
  bool get supportsBrowserAuthorization =>
      kIsWeb ||
      switch (defaultTargetPlatform) {
        TargetPlatform.windows ||
        TargetPlatform.linux ||
        TargetPlatform.macOS => true,
        _ => false,
      };

  @override
  Future<CloudSyncState> configureDrive(
    int revision,
    String clientId,
    String accountLabel,
  ) => _change(
    (db) => api.driveConfigure(
      db: db,
      revision: revision,
      clientId: clientId,
      accountLabel: accountLabel,
    ),
  );

  @override
  Future<DriveAuthorization> beginAuthorization(int revision, String reply) =>
      _run((db) async {
        final auth = await api.driveBegin(
          db: db,
          revision: revision,
          reply: reply,
        );
        return (state: _state(auth.state), url: Uri.parse(auth.url));
      });

  @override
  Future<bool> openAuthorization(Uri url) async {
    try {
      return await openExternalBrowser(url);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<CloudSyncState> cancelAuthorization(int revision) => _change(
    (db) => api.driveCancelAuthorization(db: db, revision: revision),
    access: _Access.local,
  );

  @override
  Future<CloudSyncState> exchange(
    int revision,
    String callback, {
    String? clientSecret,
  }) => _change(
    (db) => api.driveExchange(
      db: db,
      revision: revision,
      callback: callback,
      clientSecret: clientSecret,
    ),
  );

  @override
  Future<CloudSyncState> saveToken(
    int revision,
    String accessToken, {
    String? refreshToken,
  }) => _change(
    (db) => api.driveSaveToken(
      db: db,
      revision: revision,
      accessToken: accessToken,
      refreshToken: refreshToken,
    ),
  );

  @override
  Future<CloudSyncState> refresh(int revision, {String? clientSecret}) =>
      _change(
        (db) => api.driveRefresh(
          db: db,
          revision: revision,
          clientSecret: clientSecret,
        ),
      );

  @override
  Future<CloudSyncState> disconnect(int revision) =>
      _change((db) => api.driveDisconnect(db: db, revision: revision));

  DriveFile _file(wire.DriveFile file) => (id: file.id, name: file.name);

  @override
  Future<List<DriveFile>> listBackups() => _run(
    (db) async =>
        (await api.driveList(db: db)).map(_file).toList(growable: false),
  );

  @override
  Future<List<DriveBackupChoice>?> backupChoices() =>
      _run((db) async => _backupChoices(await api.driveBackupChoices(db: db)));

  List<DriveBackupChoice>? _backupChoices(
    List<wire.DriveBackupChoice>? choices,
  ) {
    return choices
        ?.map(
          (row) => (
            file: _file(row.file),
            modifiedAtMs: row.modifiedAtMs,
            bytes: row.bytes,
            revision: row.revision,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> deleteChoice(DriveBackupChoice choice) => _run(
    (db) => api.driveDeleteChoice(
      db: db,
      fileId: choice.file.id,
      revision: choice.revision,
    ),
  );

  @override
  Future<DriveFile> upload(String transfer, {required int revision}) => _run(
    (db) async => _file(
      await api.driveUploadChecked(
        db: db,
        transfer: transfer,
        revision: revision,
      ),
    ),
  );

  @override
  Future<BackupReport?> restore(
    DriveFile file,
    String transfer,
    Future<bool> Function(BackupReport) approve,
  ) => _restore(file, transfer, approve);

  @override
  Future<BackupReport?> restoreChoice(
    DriveBackupChoice choice,
    String transfer,
    Future<bool> Function(BackupReport) approve,
  ) => _restore(choice.file, transfer, approve, revision: choice.revision);

  Future<BackupReport?> _restore(
    DriveFile file,
    String transfer,
    Future<bool> Function(BackupReport) approve, {
    String? revision,
  }) => _run((db) async {
    final preview = revision == null
        ? await api.drivePreview(db: db, fileId: file.id, transfer: transfer)
        : await api.drivePreviewChoice(
            db: db,
            fileId: file.id,
            transfer: transfer,
            revision: revision,
          );
    var applying = false;
    try {
      if (!await approve(mapBackupReport(preview.report))) return null;
      return await platformBackupSchedule.duringRestore(() async {
        applying = true;
        return mapBackupReport(
          await api.driveApply(db: db, token: preview.token),
        );
      });
    } finally {
      if (!applying) {
        await api.driveDiscard(db: db, token: preview.token);
      }
    }
  });

  @override
  Future<void> deleteBackup(DriveFile file) =>
      _run((db) => api.driveDelete(db: db, fileId: file.id));

  @override
  Future<DriveProgress?> progress(String transfer) => _run((db) async {
    final value = await api.driveProgress(db: db, transfer: transfer);
    return value == null ? null : (bytes: value.bytes, total: value.total);
  }, access: _Access.local);

  @override
  Future<void> cancel(String transfer) => _run(
    (db) => api.driveCancel(db: db, transfer: transfer),
    access: _Access.local,
  );
}
