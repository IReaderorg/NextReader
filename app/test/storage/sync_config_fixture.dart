import 'package:nextreader/features/storage/domain/sync_config.dart';

/// Scripted engine responses. Parsing, defaults, validation and persistence
/// are exercised against the real Rust database in tests/sync_config.rs.
final class SyncConfigFixture implements SyncConfigurationStore {
  SyncConfigFixture({
    this.state = const SyncConfig(),
    this.projects = const {},
  });

  factory SyncConfigFixture.connected({
    String url = 'https://reader.supabase.co',
    String key = 'example-key',
    Map<SyncProject, SyncEndpoint> overrides = const {},
  }) {
    final same = SyncEndpoint(url: url, anonKey: key, acceptsSession: true);
    return SyncConfigFixture(
      state: SyncConfig(
        revision: 1,
        configured: true,
        singleUrl: url,
        hasSingleKey: true,
        hasOverrides: overrides.isNotEmpty,
        authUrl: url,
        readingUrl: url,
        libraryUrl: url,
      ),
      projects: {
        for (final role in SyncProject.values) role: same,
        ...overrides,
      },
    );
  }

  SyncConfig state;
  final Map<SyncProject, SyncEndpoint> projects;
  final calls = <(String, int)>[];
  final keys = <String?>[];
  final urls = <String>[];
  String? imported;
  String exportText = '';
  Object? failure;
  SyncConfig? next;
  bool? wifi;
  int? port;
  bool? scheduled;
  int? interval;
  bool? covers;

  @override
  Future<SyncConfig> load() async => state;

  @override
  Future<SyncConnections> connections({int? revision}) async =>
      SyncConnections(revision: state.revision, projects: projects);

  Future<SyncConfig> _result(String operation, int revision) async {
    calls.add((operation, revision));
    if (failure case final problem?) throw problem;
    if (next case final response?) {
      state = response;
      next = null;
    }
    return state;
  }

  @override
  Future<SyncConfig> update(
    int revision, {
    bool? autoBackupEnabled,
    int? backupIntervalHours,
    int? maxLocalBackups,
    bool? includeCovers,
    bool? wifiSyncEnabled,
    int? wifiSyncPort,
  }) {
    wifi = wifiSyncEnabled;
    port = wifiSyncPort;
    scheduled = autoBackupEnabled;
    interval = backupIntervalHours;
    covers = includeCovers;
    return _result('update', revision);
  }

  @override
  Future<SyncConfig> project(int revision, String url, {String? anonKey}) {
    urls.add(url);
    keys.add(anonKey);
    return _result('project', revision);
  }

  @override
  Future<SyncConfig> importConfig(int revision, String text) {
    imported = text;
    return _result('import', revision);
  }

  @override
  Future<SyncConfig> clear(int revision) => _result('clear', revision);

  @override
  Future<String> exportConfig(int revision) async {
    await _result('export', revision);
    return exportText;
  }
}
