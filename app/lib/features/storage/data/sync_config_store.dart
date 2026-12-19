import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/sync_config.dart';

/// The wire enum escapes Dart keywords. Domain names keep the project role.
String syncProjectName(wire.SyncProject role) =>
    role == wire.SyncProject.library_ ? SyncProject.library.name : role.name;

/// Thin boundary for native and web calls. Only build inputs and explicit
/// replacement requests carry keys into the engine.
final class EngineSyncConfigStore implements SyncConfigurationStore {
  EngineSyncConfigStore({String? database})
    : _database = EngineDatabase(database);

  final EngineDatabase _database;
  bool _bootstrapped = false;
  static final _defaults = _buildDefaults();

  static wire.SyncDefaults? _buildDefaults() {
    final values = [
      (
        wire.SyncProject.single,
        const String.fromEnvironment('SUPABASE_URL'),
        const String.fromEnvironment('SUPABASE_ANON_KEY'),
      ),
      (
        wire.SyncProject.auth,
        const String.fromEnvironment('SUPABASE_AUTH_URL'),
        const String.fromEnvironment('SUPABASE_AUTH_KEY'),
      ),
      (
        wire.SyncProject.reading,
        const String.fromEnvironment('SUPABASE_READING_URL'),
        const String.fromEnvironment('SUPABASE_READING_KEY'),
      ),
      (
        wire.SyncProject.library_,
        const String.fromEnvironment('SUPABASE_LIBRARY_URL'),
        const String.fromEnvironment('SUPABASE_LIBRARY_KEY'),
      ),
      (
        wire.SyncProject.bookReviews,
        const String.fromEnvironment('SUPABASE_BOOK_REVIEWS_URL'),
        const String.fromEnvironment('SUPABASE_BOOK_REVIEWS_KEY'),
      ),
      (
        wire.SyncProject.chapterReviews,
        const String.fromEnvironment('SUPABASE_CHAPTER_REVIEWS_URL'),
        const String.fromEnvironment('SUPABASE_CHAPTER_REVIEWS_KEY'),
      ),
      (
        wire.SyncProject.badges,
        const String.fromEnvironment('SUPABASE_BADGES_URL'),
        const String.fromEnvironment('SUPABASE_BADGES_KEY'),
      ),
      (
        wire.SyncProject.analytics,
        const String.fromEnvironment('SUPABASE_ANALYTICS_URL'),
        const String.fromEnvironment('SUPABASE_ANALYTICS_KEY'),
      ),
    ];
    const proxy = String.fromEnvironment('COMMUNITY_PROXY_URL');
    const catalog = String.fromEnvironment('PLUGIN_REPO_URL');
    final projects = [
      for (final (project, url, key) in values)
        if (url.isNotEmpty || key.isNotEmpty)
          wire.SyncProjectInput(project: project, url: url, anonKey: key),
    ];
    if (projects.isEmpty && proxy.isEmpty && catalog.isEmpty) return null;
    return wire.SyncDefaults(
      projects: projects,
      communityProxyUrl: proxy,
      pluginRepoUrl: catalog,
    );
  }

  Future<T> _run<T>(
    String action,
    Future<T> Function(String db) operation,
  ) async {
    try {
      return await operation(await _database.path);
    } on SyncConfigFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'syncConfig.invalid' => SyncConfigIssue.invalid,
        'syncConfig.stale' => SyncConfigIssue.stale,
        'syncConfig.unconfigured' => SyncConfigIssue.unconfigured,
        'syncConfig.review' => SyncConfigIssue.review,
        _ => SyncConfigIssue.storage,
      };
      Error.throwWithStackTrace(SyncConfigFailure(issue, action), stack);
    }
  }

  Future<SyncConfig> _view(
    String action,
    Future<wire.SyncConfigView> Function(String db) operation,
  ) => _run(action, (db) async {
    final view = await operation(db);
    return SyncConfig(
      revision: view.revision,
      singleUrl: view.singleUrl,
      hasSingleKey: view.hasSingleKey,
      configured: view.configured,
      hasOverrides: view.hasOverrides,
      requiresReview: view.requiresReview,
      authUrl: view.authUrl,
      readingUrl: view.readingUrl,
      libraryUrl: view.libraryUrl,
      autoBackupEnabled: view.autoBackupEnabled,
      backupIntervalHours: view.backupIntervalHours,
      maxLocalBackups: view.maxLocalBackups,
      includeCovers: view.includeCovers,
      wifiSyncEnabled: view.wifiSyncEnabled,
      wifiSyncPort: view.wifiSyncPort,
    );
  });

  @override
  Future<SyncConfig> load() => _view('load', (db) async {
    final view = await api.syncConfigLoad(
      db: db,
      defaults: _bootstrapped ? null : _defaults,
    );
    _bootstrapped = true;
    return view;
  });

  @override
  Future<SyncConfig> update(
    int revision, {
    bool? autoBackupEnabled,
    int? backupIntervalHours,
    int? maxLocalBackups,
    bool? includeCovers,
    bool? wifiSyncEnabled,
    int? wifiSyncPort,
  }) => _view(
    'update',
    (db) => api.syncConfigUpdate(
      db: db,
      revision: revision,
      patch: wire.SyncSettingsPatch(
        autoBackupEnabled: autoBackupEnabled,
        backupIntervalHours: backupIntervalHours,
        maxLocalBackups: maxLocalBackups,
        includeCovers: includeCovers,
        wifiSyncEnabled: wifiSyncEnabled,
        wifiSyncPort: wifiSyncPort,
      ),
    ),
  );

  @override
  Future<SyncConfig> project(int revision, String url, {String? anonKey}) =>
      _view(
        'project',
        (db) => api.syncConfigProject(
          db: db,
          revision: revision,
          url: url,
          anonKey: anonKey,
        ),
      );

  @override
  Future<SyncConfig> importConfig(int revision, String text) => _view(
    'import',
    (db) => api.syncConfigImport(db: db, revision: revision, text: text),
  );

  @override
  Future<SyncConfig> clear(int revision) =>
      _view('clear', (db) => api.syncConfigClear(db: db, revision: revision));

  @override
  Future<String> exportConfig(int revision) =>
      _run('export', (db) => api.syncConfigExport(db: db, revision: revision));

  @override
  Future<SyncConnections> connections({int? revision}) => _run('connections', (
    db,
  ) async {
    if (!_bootstrapped && _defaults != null && revision == null) {
      await load();
    }
    final data = await api.syncConfigConnections(db: db, revision: revision);
    return SyncConnections(
      revision: data.revision,
      projects: Map.unmodifiable({
        for (final row in data.projects)
          SyncProject.values.byName(syncProjectName(row.project)): SyncEndpoint(
            url: row.url,
            anonKey: row.anonKey,
            acceptsSession: data.sessionProjects.contains(row.project),
          ),
      }),
      pluginRepoUrl: data.pluginRepoUrl,
      communityProxyUrl: data.communityProxyUrl,
    );
  });
}
