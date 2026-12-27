import 'dart:async';

import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/storage/domain/cloud_sync.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';

/// Scripted outcomes only. The Rust-backed tests cover persistence and transport.
class CloudFixture implements CloudSyncStore {
  CloudFixture({this.state = const CloudSyncState()});
  CloudSyncState state;
  Object? failure;
  int requested = 0;
  int uploaded = 0;
  int? uploadRevision;
  int applied = 0;
  int discarded = 0;
  int cancelled = 0;
  bool deleted = false;
  final waiting = Completer<void>();
  bool pauseUpload = false;
  int? resetRevision;
  @override
  Future<int> recoveryRevision() async => 17;
  @override
  Future<CloudSyncState> reset(int revision) async {
    resetRevision = revision;
    failure = null;
    return state;
  }

  final List<bool> manifests = [];
  bool browserOpened = false;
  bool callbackReceived = false;
  bool tokenReceived = false;
  @override
  bool supportsBrowserAuthorization = true;
  static const file = (id: 'opaque-id', name: 'NextReader-cloud.nrb');
  static const report = (
    added: 2,
    duplicates: 1,
    unavailable: 0,
    quotes: 0,
    reviews: 0,
    translations: 0,
    warnings: <BackupNotice>[(kind: BackupNoticeKind.readingRules, count: 4)],
  );

  @override
  Future<CloudSyncState> load() async {
    if (failure case final problem?) throw problem;
    return state;
  }

  @override
  Future<CloudSyncState> enqueueSnapshot(int revision) async =>
      state = const CloudSyncState(
        revision: 1,
        queue: [CloudMutation(title: 'Redwood', chapter: 1, progress: .4)],
      );
  @override
  Future<CloudSyncState> syncQueue(int revision, SyncConfig config) async {
    requested++;
    if (failure case final problem?) throw problem;
    return state;
  }

  @override
  Future<CloudSyncState> syncLibrary(
    int revision,
    SyncConfig config, {
    required bool includeManifest,
  }) async {
    manifests.add(includeManifest);
    return state;
  }

  @override
  Future<DriveAuthorization> beginAuthorization(
    int revision,
    String reply,
  ) async {
    state = const CloudSyncState(
      revision: 2,
      drive: CloudDrive(clientId: 'client-ui', pending: true),
    );
    return (state: state, url: Uri.https('example.invalid', '/start'));
  }

  @override
  Future<bool> openAuthorization(Uri url) async => browserOpened = true;

  @override
  Future<CloudSyncState> exchange(
    int revision,
    String callback, {
    String? clientSecret,
  }) async {
    callbackReceived = revision == 2 && callback.isEmpty;
    return state = const CloudSyncState(
      revision: 3,
      drive: CloudDrive(
        clientId: 'client-ui',
        connected: true,
        hasAccessToken: true,
      ),
    );
  }

  @override
  Future<CloudSyncState> saveToken(
    int revision,
    String accessToken, {
    String? refreshToken,
  }) async {
    tokenReceived = accessToken.isNotEmpty;
    return state = const CloudSyncState(
      revision: 4,
      drive: CloudDrive(connected: true, hasAccessToken: true),
    );
  }

  @override
  Future<DriveFile> upload(String transfer, {required int revision}) async {
    uploadRevision = revision;
    uploaded++;
    if (pauseUpload) {
      await waiting.future;
      throw const CloudException(CloudIssue.cancelled);
    }
    return file;
  }

  @override
  Future<DriveProgress?> progress(String transfer) async =>
      (bytes: 100, total: 200);
  @override
  Future<void> cancel(String transfer) async {
    cancelled++;
    waiting.complete();
  }

  @override
  Future<List<DriveFile>> listBackups() async => deleted ? [] : [file];
  @override
  Future<BackupReport?> restore(
    DriveFile file,
    String transfer,
    Future<bool> Function(BackupReport) approve,
  ) async {
    if (!await approve(report)) {
      discarded++;
      return null;
    }
    applied++;
    state = CloudSyncState(
      revision: state.revision + 1,
      drive: state.drive,
      strategy: CloudStrategy.keepRemote,
    );
    return report;
  }

  @override
  Future<void> deleteBackup(DriveFile file) async => deleted = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
