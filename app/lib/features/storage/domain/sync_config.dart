/// Redacted, revisioned settings shown in Sync & Cloud Backup.
final class SyncConfig {
  const SyncConfig({
    this.revision = 0,
    this.singleUrl = '',
    this.hasSingleKey = false,
    this.configured = false,
    this.hasOverrides = false,
    this.requiresReview = false,
    this.authUrl,
    this.readingUrl,
    this.libraryUrl,
    this.autoBackupEnabled = false,
    this.backupIntervalHours = 24,
    this.maxLocalBackups = 5,
    this.includeCovers = true,
    this.wifiSyncEnabled = false,
    this.wifiSyncPort = 18787,
  });

  final int revision;
  final String singleUrl;
  final bool hasSingleKey;
  final bool configured;
  final bool hasOverrides;
  final bool requiresReview;
  final String? authUrl;
  final String? readingUrl;
  final String? libraryUrl;
  final bool autoBackupEnabled;
  final int backupIntervalHours;
  final int maxLocalBackups;
  final bool includeCovers;
  final bool wifiSyncEnabled;
  final int wifiSyncPort;
}

enum SyncConfigIssue { invalid, stale, review, unconfigured, storage }

final class SyncConfigFailure implements Exception {
  const SyncConfigFailure(this.issue, this.operation);

  final SyncConfigIssue issue;
  final String operation;
}

abstract interface class SyncDefaultsRestorer {
  bool get canRestoreDefaults;
  Future<SyncConfig> restoreDefaults(int revision);
}

abstract interface class SyncConfigTester {
  Future<void> probe(int revision, String url, {String? anonKey});
}

final class SyncProbeUnavailable implements Exception {
  const SyncProbeUnavailable();
}

abstract interface class SyncConfigStore {
  Future<SyncConfig> load();
  Future<SyncConfig> update(
    int revision, {
    bool? autoBackupEnabled,
    int? backupIntervalHours,
    int? maxLocalBackups,
    bool? includeCovers,
    bool? wifiSyncEnabled,
    int? wifiSyncPort,
  });
  Future<SyncConfig> project(int revision, String url, {String? anonKey});
  Future<SyncConfig> importConfig(int revision, String text);
  Future<SyncConfig> clear(int revision);
  Future<String> exportConfig(int revision);
}
