import 'package:nextreader/features/storage/domain/sync_config.dart';

/// Scripted engine responses. Parsing, defaults, validation and persistence
/// are exercised against the real Rust database in tests/sync_config.rs.
final class SyncConfigFixture implements SyncConfigStore {
  SyncConfigFixture({this.state = const SyncConfig()});

  factory SyncConfigFixture.connected({
    String url = 'https://reader.supabase.co',
  }) => SyncConfigFixture(
    state: SyncConfig(
      revision: 1,
      configured: true,
      singleUrl: url,
      hasSingleKey: true,
      authUrl: url,
      readingUrl: url,
      libraryUrl: url,
    ),
  );

  SyncConfig state;
  final calls = <(String, int)>[];
  final keys = <String?>[];
  final urls = <String>[];
  String? imported;
  String exportText = '';
  Object? failure;
  Object? loadFailure;
  SyncConfig? next;
  bool? wifi;
  int? port;
  bool? scheduled;
  int? interval;
  bool? covers;

  @override
  Future<SyncConfig> load() async {
    if (loadFailure case final issue?) throw issue;
    return state;
  }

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
