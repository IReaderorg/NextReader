/// Local Sync, Supabase Cloud Backup, and WiFi Sync configuration persisted
/// on-device. No credentials or remote endpoints are hardcoded.
final class SyncConfig {
  const SyncConfig({
    this.supabaseUrl = '',
    this.supabaseAnonKey = '',
    this.autoBackupEnabled = false,
    this.backupIntervalHours = 24,
    this.maxLocalBackups = 5,
    this.includeCovers = true,
    this.wifiSyncEnabled = false,
    this.wifiSyncPort = 18787,
  });

  final String supabaseUrl;
  final String supabaseAnonKey;
  final bool autoBackupEnabled;
  final int backupIntervalHours;
  final int maxLocalBackups;
  final bool includeCovers;
  final bool wifiSyncEnabled;
  final int wifiSyncPort;

  bool get hasSupabase =>
      supabaseUrl.trim().isNotEmpty && supabaseAnonKey.trim().isNotEmpty;

  static String? validateSupabaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (uri.host == 'localhost' || uri.host == '127.0.0.1'))) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return 'Enter a valid HTTPS Supabase project URL (or local http://127.0.0.1).';
    }
    return null;
  }

  SyncConfig copyWith({
    String? supabaseUrl,
    String? supabaseAnonKey,
    bool? autoBackupEnabled,
    int? backupIntervalHours,
    int? maxLocalBackups,
    bool? includeCovers,
    bool? wifiSyncEnabled,
    int? wifiSyncPort,
  }) => SyncConfig(
    supabaseUrl: supabaseUrl ?? this.supabaseUrl,
    supabaseAnonKey: supabaseAnonKey ?? this.supabaseAnonKey,
    autoBackupEnabled: autoBackupEnabled ?? this.autoBackupEnabled,
    backupIntervalHours: backupIntervalHours ?? this.backupIntervalHours,
    maxLocalBackups: maxLocalBackups ?? this.maxLocalBackups,
    includeCovers: includeCovers ?? this.includeCovers,
    wifiSyncEnabled: wifiSyncEnabled ?? this.wifiSyncEnabled,
    wifiSyncPort: wifiSyncPort ?? this.wifiSyncPort,
  );

  Map<String, Object?> toJson() => {
    'supabaseUrl': supabaseUrl,
    'supabaseAnonKey': supabaseAnonKey,
    'autoBackupEnabled': autoBackupEnabled,
    'backupIntervalHours': backupIntervalHours,
    'maxLocalBackups': maxLocalBackups,
    'includeCovers': includeCovers,
    'wifiSyncEnabled': wifiSyncEnabled,
    'wifiSyncPort': wifiSyncPort,
  };

  static SyncConfig fromJson(Object? raw) {
    if (raw is! Map) return const SyncConfig();
    final interval = raw['backupIntervalHours'];
    final maxBackups = raw['maxLocalBackups'];
    final port = raw['wifiSyncPort'];
    return SyncConfig(
      supabaseUrl: raw['supabaseUrl'] is String
          ? raw['supabaseUrl'] as String
          : '',
      supabaseAnonKey: raw['supabaseAnonKey'] is String
          ? raw['supabaseAnonKey'] as String
          : '',
      autoBackupEnabled: raw['autoBackupEnabled'] == true,
      backupIntervalHours: interval is int ? interval.clamp(6, 168) : 24,
      maxLocalBackups: maxBackups is int ? maxBackups.clamp(1, 30) : 5,
      includeCovers: raw['includeCovers'] != false,
      wifiSyncEnabled: raw['wifiSyncEnabled'] == true,
      wifiSyncPort: port is int ? port.clamp(1024, 65535) : 18787,
    );
  }
}

abstract interface class SyncConfigStore {
  Future<SyncConfig> load();
  Future<void> save(SyncConfig config);
}
