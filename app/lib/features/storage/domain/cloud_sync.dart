import '../../library/domain/library.dart';
import 'sync_config.dart';

enum CloudStrategy { keepLocal, keepRemote, mergeLatest }

enum CloudChoice { local, remote }

enum CloudEntity { librarySnapshot, book }

enum CloudFailure { network, rejected }

enum CloudOperation { queue, library, keptLocal, keptRemote }

enum CloudIssue {
  invalid,
  empty,
  limit,
  stale,
  storage,
  config,
  account,
  requeue,
  network,
  rejected,
  remote,
  manifest,
  device,
  currentDevice,
  busy,
  authorization,
  expired,
  denied,
  callback,
  pending,
  unavailable,
  upgrade,
  chapterUnavailable,
  preview,
  cancelled,
  disconnect,
  unknown,
}

final class CloudException implements Exception {
  const CloudException(this.issue);
  final CloudIssue issue;

  @override
  String toString() => 'CloudException(${issue.name})';
}

/// Only UI data leaves the engine. In particular, a book's sync identifier
/// and any opaque legacy summary never become a visible book title.
final class CloudMutation {
  const CloudMutation({
    this.kind = CloudEntity.book,
    this.title = '',
    this.chapter,
    this.progress,
    this.bookCount,
    this.attempts = 0,
    this.failure,
  });
  final CloudEntity kind;
  final String title;
  final int? chapter;
  final double? progress;
  final int? bookCount;
  final int attempts;
  final CloudFailure? failure;
}

typedef CloudPosition = ({int? chapter, double? progress, int updatedAtMs});
typedef CloudConflict = ({
  String id,
  CloudEntity kind,
  String title,
  CloudPosition local,
  CloudPosition remote,
});
typedef CloudDevice = ({
  String id,
  String name,
  String platform,
  String fingerprint,
  bool isCurrent,
  bool revoked,
});
typedef CloudReport = ({
  CloudOperation operation,
  int pushed,
  int pulled,
  int failed,
});

final class CloudDrive {
  const CloudDrive({
    this.clientId = '',
    this.accountLabel = '',
    this.connected = false,
    this.hasAccessToken = false,
    this.hasRefreshToken = false,
    this.pending = false,
  });
  final String clientId;
  final String accountLabel;
  final bool connected;
  final bool hasAccessToken;
  final bool hasRefreshToken;
  final bool pending;
}

final class CloudSyncState {
  const CloudSyncState({
    this.revision = 0,
    this.queue = const [],
    this.conflicts = const [],
    this.devices = const [],
    this.strategy = CloudStrategy.mergeLatest,
    this.lastSyncedAtMs = 0,
    this.report,
    this.drive = const CloudDrive(),
  });
  final int revision;
  final List<CloudMutation> queue;
  final List<CloudConflict> conflicts;
  final List<CloudDevice> devices;
  final CloudStrategy strategy;
  final int lastSyncedAtMs;
  final CloudReport? report;
  final CloudDrive drive;
}

typedef DriveFile = ({String id, String name});
typedef DriveProgress = ({int bytes, int? total});
typedef DriveAuthorization = ({CloudSyncState state, Uri url});

typedef DriveBackupChoice = ({
  DriveFile file,
  int? modifiedAtMs,
  int? bytes,
  String revision,
});

abstract interface class ReviewedDriveBackups {
  /// Only a host without this operation can return null. An empty list means
  /// there are no eligible backups for the current account.
  Future<List<DriveBackupChoice>?> backupChoices();
  Future<BackupReport?> restoreChoice(
    DriveBackupChoice choice,
    String transfer,
    Future<bool> Function(BackupReport) approve,
  );
  Future<void> deleteChoice(DriveBackupChoice choice);
}

abstract interface class CloudSyncStore {
  Future<CloudSyncState> load();
  Future<int> recoveryRevision();
  Future<CloudSyncState> reset(int revision);
  Future<CloudSyncState> enqueueSnapshot(int revision);
  Future<CloudSyncState> setStrategy(int revision, CloudStrategy strategy);
  Future<CloudSyncState> resolve(int revision, String id, CloudChoice choice);
  Future<CloudSyncState> syncQueue(int revision, SyncConfig config);
  Future<CloudSyncState> syncLibrary(
    int revision,
    SyncConfig config, {
    required bool includeManifest,
  });
  Future<CloudSyncState> registerDevice(
    int revision,
    String name,
    String platform,
  );
  Future<CloudSyncState> renameDevice(int revision, String id, String name);
  Future<CloudSyncState> revokeDevice(int revision, String id);

  bool get supportsBrowserAuthorization;
  Future<CloudSyncState> configureDrive(
    int revision,
    String clientId,
    String accountLabel,
  );
  Future<DriveAuthorization> beginAuthorization(int revision, String reply);
  Future<bool> openAuthorization(Uri url);
  Future<CloudSyncState> cancelAuthorization(int revision);
  Future<CloudSyncState> exchange(
    int revision,
    String callback, {
    String? clientSecret,
  });
  Future<CloudSyncState> saveToken(
    int revision,
    String accessToken, {
    String? refreshToken,
  });
  Future<CloudSyncState> refresh(int revision, {String? clientSecret});
  Future<CloudSyncState> disconnect(int revision);

  Future<List<DriveFile>> listBackups();
  Future<DriveFile> upload(String transfer, {required int revision});
  Future<BackupReport?> restore(
    DriveFile file,
    String transfer,
    Future<bool> Function(BackupReport) approve,
  );
  Future<void> deleteBackup(DriveFile file);
  Future<DriveProgress?> progress(String transfer);
  Future<void> cancel(String transfer);
}
