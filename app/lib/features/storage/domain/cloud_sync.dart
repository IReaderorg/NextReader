import 'dart:typed_data';

// Pure-Dart domain models for Supabase Remote Sync Queue, Conflict Resolution,
// Cloud OAuth (Google Drive & Trackers), and Trusted Device Management.

enum ConflictStrategy {
  keepLocal,
  keepRemote,
  mergeLatest;

  String get label => switch (this) {
    ConflictStrategy.keepLocal => 'Keep Local',
    ConflictStrategy.keepRemote => 'Keep Remote',
    ConflictStrategy.mergeLatest => 'Merge Latest',
  };

  static ConflictStrategy parse(Object? raw) {
    if (raw is String) {
      for (final s in ConflictStrategy.values) {
        if (s.name == raw) return s;
      }
    }
    return ConflictStrategy.mergeLatest;
  }
}

final class SyncQueueItem {
  const SyncQueueItem({
    required this.id,
    required this.entityType,
    required this.entityId,
    required this.summary,
    required this.updatedAtMs,
    this.attempts = 0,
    this.lastError = '',
  });

  final String id;
  final String entityType;
  final String entityId;
  final String summary;
  final int updatedAtMs;
  final int attempts;
  final String lastError;

  SyncQueueItem copyWith({int? attempts, String? lastError}) => SyncQueueItem(
    id: id,
    entityType: entityType,
    entityId: entityId,
    summary: summary,
    updatedAtMs: updatedAtMs,
    attempts: attempts ?? this.attempts,
    lastError: lastError ?? this.lastError,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'entityType': entityType,
    'entityId': entityId,
    'summary': summary,
    'updatedAtMs': updatedAtMs,
    'attempts': attempts,
    'lastError': lastError,
  };

  static SyncQueueItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final entityType = raw['entityType'];
    final entityId = raw['entityId'];
    if (id is! String || entityType is! String || entityId is! String) {
      return null;
    }
    return SyncQueueItem(
      id: id,
      entityType: entityType,
      entityId: entityId,
      summary: raw['summary'] is String ? raw['summary'] as String : entityId,
      updatedAtMs: raw['updatedAtMs'] is int ? raw['updatedAtMs'] as int : 0,
      attempts: raw['attempts'] is int ? raw['attempts'] as int : 0,
      lastError: raw['lastError'] is String ? raw['lastError'] as String : '',
    );
  }
}

final class SyncConflict {
  const SyncConflict({
    required this.id,
    required this.entityType,
    required this.entityId,
    required this.title,
    required this.localSummary,
    required this.remoteSummary,
    required this.localUpdatedAtMs,
    required this.remoteUpdatedAtMs,
  });

  final String id;
  final String entityType;
  final String entityId;
  final String title;
  final String localSummary;
  final String remoteSummary;
  final int localUpdatedAtMs;
  final int remoteUpdatedAtMs;

  /// Pure resolution decision under [strategy]. Returns `'local'` or `'remote'`.
  String winner(ConflictStrategy strategy) => switch (strategy) {
    ConflictStrategy.keepLocal => 'local',
    ConflictStrategy.keepRemote => 'remote',
    ConflictStrategy.mergeLatest =>
      localUpdatedAtMs >= remoteUpdatedAtMs ? 'local' : 'remote',
  };

  Map<String, Object?> toJson() => {
    'id': id,
    'entityType': entityType,
    'entityId': entityId,
    'title': title,
    'localSummary': localSummary,
    'remoteSummary': remoteSummary,
    'localUpdatedAtMs': localUpdatedAtMs,
    'remoteUpdatedAtMs': remoteUpdatedAtMs,
  };

  static SyncConflict? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final entityType = raw['entityType'];
    final entityId = raw['entityId'];
    final title = raw['title'];
    if (id is! String ||
        entityType is! String ||
        entityId is! String ||
        title is! String) {
      return null;
    }
    return SyncConflict(
      id: id,
      entityType: entityType,
      entityId: entityId,
      title: title,
      localSummary: raw['localSummary'] is String
          ? raw['localSummary'] as String
          : '',
      remoteSummary: raw['remoteSummary'] is String
          ? raw['remoteSummary'] as String
          : '',
      localUpdatedAtMs: raw['localUpdatedAtMs'] is int
          ? raw['localUpdatedAtMs'] as int
          : 0,
      remoteUpdatedAtMs: raw['remoteUpdatedAtMs'] is int
          ? raw['remoteUpdatedAtMs'] as int
          : 0,
    );
  }
}

final class TrustedDevice {
  const TrustedDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.fingerprint,
    required this.addedAtMs,
    required this.lastActiveAtMs,
    this.isCurrent = false,
    this.revoked = false,
  });

  final String id;
  final String name;
  final String platform;
  final String fingerprint;
  final int addedAtMs;
  final int lastActiveAtMs;
  final bool isCurrent;
  final bool revoked;

  TrustedDevice copyWith({String? name, int? lastActiveAtMs, bool? revoked}) =>
      TrustedDevice(
        id: id,
        name: name ?? this.name,
        platform: platform,
        fingerprint: fingerprint,
        addedAtMs: addedAtMs,
        lastActiveAtMs: lastActiveAtMs ?? this.lastActiveAtMs,
        isCurrent: isCurrent,
        revoked: revoked ?? this.revoked,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'platform': platform,
    'fingerprint': fingerprint,
    'addedAtMs': addedAtMs,
    'lastActiveAtMs': lastActiveAtMs,
    'isCurrent': isCurrent,
    'revoked': revoked,
  };

  static TrustedDevice? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || name is! String || id.isEmpty || name.isEmpty) {
      return null;
    }
    return TrustedDevice(
      id: id,
      name: name,
      platform: raw['platform'] is String
          ? raw['platform'] as String
          : 'Desktop',
      fingerprint: raw['fingerprint'] is String
          ? raw['fingerprint'] as String
          : 'device',
      addedAtMs: raw['addedAtMs'] is int ? raw['addedAtMs'] as int : 0,
      lastActiveAtMs: raw['lastActiveAtMs'] is int
          ? raw['lastActiveAtMs'] as int
          : 0,
      isCurrent: raw['isCurrent'] == true,
      revoked: raw['revoked'] == true,
    );
  }
}

final class CloudOAuthState {
  const CloudOAuthState({
    this.googleClientId = '',
    this.googleAccountLabel = '',
    this.googleConnected = false,
    this.hasGoogleAccessToken = false,
    this.hasGoogleRefreshToken = false,
    this.pendingStateToken = '',
    this.lastCallbackSummary = '',
  });

  static const callbackUri = 'nextreader://oauth/callback';

  final String googleClientId;
  final String googleAccountLabel;
  final bool googleConnected;
  final bool hasGoogleAccessToken;
  final bool hasGoogleRefreshToken;
  final String pendingStateToken;
  final String lastCallbackSummary;

  Uri? buildGoogleDriveAuthUri() {
    final clientId = googleClientId.trim();
    if (clientId.isEmpty || pendingStateToken.isEmpty) return null;
    return Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': clientId,
      'redirect_uri': callbackUri,
      'response_type': 'code',
      'scope': 'https://www.googleapis.com/auth/drive.appdata',
      'access_type': 'offline',
      'state': pendingStateToken,
    });
  }

  /// Validates an OAuth redirect callback URI against [pendingStateToken].
  ({bool ok, String message, String? code}) verifyCallbackUri(String rawUri) {
    final uri = Uri.tryParse(rawUri.trim());
    if (uri == null || uri.scheme != 'nextreader' || uri.host != 'oauth') {
      return (
        ok: false,
        message: 'Expected a nextreader://oauth/callback redirect URI.',
        code: null,
      );
    }
    final error = uri.queryParameters['error'];
    if (error != null && error.isNotEmpty) {
      return (ok: false, message: 'Provider denied OAuth: $error', code: null);
    }
    final state = uri.queryParameters['state'] ?? '';
    if (pendingStateToken.isNotEmpty && state != pendingStateToken) {
      return (
        ok: false,
        message:
            'OAuth state mismatch (CSRF check failed). Start a fresh flow.',
        code: null,
      );
    }
    final code = uri.queryParameters['code'] ?? '';
    if (code.isEmpty) {
      return (
        ok: false,
        message: 'Missing authorization code in callback URI.',
        code: null,
      );
    }
    return (
      ok: true,
      message: 'Verified OAuth authorization callback.',
      code: code,
    );
  }

  CloudOAuthState copyWith({
    String? googleClientId,
    String? googleAccountLabel,
    bool? googleConnected,
    bool? hasGoogleAccessToken,
    bool? hasGoogleRefreshToken,
    String? pendingStateToken,
    String? lastCallbackSummary,
  }) => CloudOAuthState(
    googleClientId: googleClientId ?? this.googleClientId,
    googleAccountLabel: googleAccountLabel ?? this.googleAccountLabel,
    googleConnected: googleConnected ?? this.googleConnected,
    hasGoogleAccessToken: hasGoogleAccessToken ?? this.hasGoogleAccessToken,
    hasGoogleRefreshToken: hasGoogleRefreshToken ?? this.hasGoogleRefreshToken,
    pendingStateToken: pendingStateToken ?? this.pendingStateToken,
    lastCallbackSummary: lastCallbackSummary ?? this.lastCallbackSummary,
  );

  Map<String, Object?> toJson() => {
    'googleClientId': googleClientId,
    'googleAccountLabel': googleAccountLabel,
    'googleConnected': googleConnected,
    'hasGoogleAccessToken': hasGoogleAccessToken,
    'hasGoogleRefreshToken': hasGoogleRefreshToken,
    'pendingStateToken': pendingStateToken,
    'lastCallbackSummary': lastCallbackSummary,
  };

  static CloudOAuthState fromJson(Object? raw) {
    if (raw is! Map) return const CloudOAuthState();
    return CloudOAuthState(
      googleClientId: raw['googleClientId'] is String
          ? raw['googleClientId'] as String
          : '',
      googleAccountLabel: raw['googleAccountLabel'] is String
          ? raw['googleAccountLabel'] as String
          : '',
      googleConnected: raw['googleConnected'] == true,
      hasGoogleAccessToken: raw['hasGoogleAccessToken'] == true,
      hasGoogleRefreshToken: raw['hasGoogleRefreshToken'] == true,
      pendingStateToken: raw['pendingStateToken'] is String
          ? raw['pendingStateToken'] as String
          : '',
      lastCallbackSummary: raw['lastCallbackSummary'] is String
          ? raw['lastCallbackSummary'] as String
          : '',
    );
  }
}

final class GoogleDriveBackupFile {
  const GoogleDriveBackupFile({required this.id, required this.name});

  final String id;
  final String name;
}

final class CloudSyncState {
  const CloudSyncState({
    this.queue = const [],
    this.conflicts = const [],
    this.devices = const [],
    this.conflictStrategy = ConflictStrategy.mergeLatest,
    this.lastSyncedAtMs = 0,
    this.lastResultMessage = '',
    this.oauth = const CloudOAuthState(),
  });

  final List<SyncQueueItem> queue;
  final List<SyncConflict> conflicts;
  final List<TrustedDevice> devices;
  final ConflictStrategy conflictStrategy;
  final int lastSyncedAtMs;
  final String lastResultMessage;
  final CloudOAuthState oauth;

  int get activeDeviceCount => devices.where((d) => !d.revoked).length;

  CloudSyncState copyWith({
    List<SyncQueueItem>? queue,
    List<SyncConflict>? conflicts,
    List<TrustedDevice>? devices,
    ConflictStrategy? conflictStrategy,
    int? lastSyncedAtMs,
    String? lastResultMessage,
    CloudOAuthState? oauth,
  }) => CloudSyncState(
    queue: queue ?? this.queue,
    conflicts: conflicts ?? this.conflicts,
    devices: devices ?? this.devices,
    conflictStrategy: conflictStrategy ?? this.conflictStrategy,
    lastSyncedAtMs: lastSyncedAtMs ?? this.lastSyncedAtMs,
    lastResultMessage: lastResultMessage ?? this.lastResultMessage,
    oauth: oauth ?? this.oauth,
  );
}

/// Pure-Dart payload matching IReader's `public.synced_books` Supabase schema.
final class SyncedBookPayload {
  const SyncedBookPayload({
    required this.bookId,
    required this.sourceId,
    required this.title,
    required this.bookUrl,
    this.lastRead = 0,
    this.coverUrl = '',
    this.sourceName = '',
    this.author = '',
    this.description = '',
    this.genres = '',
    this.status = 0,
    this.favorite = true,
  });

  final String bookId;
  final int sourceId;
  final String title;
  final String bookUrl;
  final int lastRead;
  final String coverUrl;
  final String sourceName;
  final String author;
  final String description;
  final String genres;
  final int status;
  final bool favorite;
}

abstract interface class CloudSyncStore {
  Future<CloudSyncState> load();
  Future<CloudSyncState> enqueue(SyncQueueItem item);
  Future<CloudSyncState> setConflictStrategy(ConflictStrategy strategy);
  Future<CloudSyncState> resolveConflict(String conflictId, String choice);
  Future<CloudSyncState> runSupabaseSync({
    required String supabaseUrl,
    required String supabaseAnonKey,
  });
  Future<CloudSyncState> syncLibraryToSupabase({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required List<SyncedBookPayload> books,
    String? manifestJson,
  });
  Future<CloudSyncState> registerDevice({
    required String name,
    required String platform,
  });
  Future<CloudSyncState> renameDevice(String deviceId, String newName);
  Future<CloudSyncState> revokeDevice(String deviceId);
  Future<CloudSyncState> saveGoogleOAuthConfig({
    required String clientId,
    String? accountLabel,
  });
  Future<CloudSyncState> beginGoogleOAuth();
  Future<CloudSyncState> completeOAuthCallback(String rawCallbackUri);
  Future<CloudSyncState> exchangeGoogleOAuthCode({
    required String code,
    String? clientSecret,
  });
  Future<CloudSyncState> saveGoogleAccessToken({
    required String accessToken,
    String? refreshToken,
  });
  Future<CloudSyncState> refreshGoogleDriveToken({String? clientSecret});
  Future<List<GoogleDriveBackupFile>> listGoogleDriveBackups();
  Future<String> uploadGoogleDriveBackup({
    required String fileName,
    required List<int> bytes,
  });
  Future<Uint8List> downloadGoogleDriveBackup(String fileId);
  Future<void> deleteGoogleDriveBackup(String fileId);
  Future<CloudSyncState> disconnectGoogleDrive();
}
