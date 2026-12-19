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

  /// Official public IReader plugin repository index (read-only JSON on GitHub).
  static const defaultPluginRepoUrl =
      'https://raw.githubusercontent.com/IReaderorg/IReader-plugins/refs/heads/gh-pages/repo/index.json';

  /// Official public IReader Discord guild widget endpoint.
  static const defaultDiscordWidgetUrl =
      'https://discord.com/api/guilds/924642990314627143/widget.json';

  /// Official IReader supporter donation page.
  static const defaultDonationUrl = 'https://kazemcodes.netlify.app';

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

/// Temporary data port used only by the two remaining service adapters.
/// Role fallback, origin validation and key selection happen in the engine.
enum SyncProject {
  auth,
  reading,
  library,
  bookReviews,
  chapterReviews,
  badges,
  analytics,
}

final class SyncEndpoint {
  const SyncEndpoint({
    required this.url,
    required this.anonKey,
    required this.acceptsSession,
  });
  final String url;
  final String anonKey;
  final bool acceptsSession;
}

final class SyncConnections {
  const SyncConnections({
    required this.revision,
    required this.projects,
    this.pluginRepoUrl = '',
    this.communityProxyUrl = '',
  });

  final int revision;
  final Map<SyncProject, SyncEndpoint> projects;
  final String pluginRepoUrl;
  final String communityProxyUrl;
}

abstract interface class SyncConnectionStore {
  Future<SyncConnections> connections({int? revision});
}

abstract interface class SyncConfigurationStore
    implements SyncConfigStore, SyncConnectionStore {}
