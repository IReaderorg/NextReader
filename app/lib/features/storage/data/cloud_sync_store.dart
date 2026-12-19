import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../platform/cloud_credentials.dart';
import '../domain/cloud_sync.dart';

/// Persisted [CloudSyncStore] implementing Supabase REST remote sync queue +
/// conflict detection/resolution, Google Drive OAuth callback verification,
/// and Trusted Device Management.
final class SharedPreferencesCloudSyncStore implements CloudSyncStore {
  SharedPreferencesCloudSyncStore({this.client, int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const _storageKey = 'storage.cloudSync.v1';

  final http.Client? client;
  final int Function() _nowMs;

  GoogleDriveBackupClient get _driveClient =>
      GoogleDriveBackupClient(client: client);

  Future<({String accessToken, String refreshToken})>
  _loadGoogleTokens() async =>
      _decodeGoogleTokens(await cloudVault.read(driveCredentialKey));

  ({String accessToken, String refreshToken}) _decodeGoogleTokens(String? raw) {
    if (raw == null || raw.isEmpty) {
      return (accessToken: '', refreshToken: '');
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return (
          accessToken: decoded['accessToken'] is String
              ? decoded['accessToken'] as String
              : '',
          refreshToken: decoded['refreshToken'] is String
              ? decoded['refreshToken'] as String
              : '',
        );
      }
    } catch (_) {}
    return (accessToken: '', refreshToken: '');
  }

  String _encodeGoogleTokens({
    required String accessToken,
    required String refreshToken,
  }) => jsonEncode({
    'accessToken': accessToken.trim(),
    'refreshToken': refreshToken.trim(),
  });

  String _currentPlatformLabel() {
    if (kIsWeb) return 'Web (nextreader-server)';
    return switch (defaultTargetPlatform) {
      TargetPlatform.windows => 'Windows Desktop',
      TargetPlatform.android => 'Android',
      TargetPlatform.linux => 'Linux Desktop',
      TargetPlatform.macOS => 'macOS Desktop',
      TargetPlatform.iOS => 'iOS',
      TargetPlatform.fuchsia => 'Fuchsia',
    };
  }

  String _randomHex(int length) {
    final rand = Random.secure();
    const chars = '0123456789abcdef';
    return List.generate(
      length,
      (_) => chars[rand.nextInt(chars.length)],
    ).join();
  }

  CloudSyncState _initialState() {
    final now = _nowMs();
    final platform = _currentPlatformLabel();
    return CloudSyncState(
      devices: [
        TrustedDevice(
          id: 'device-current',
          name: 'This $platform',
          platform: platform,
          fingerprint: _randomHex(12),
          addedAtMs: now,
          lastActiveAtMs: now,
          isCurrent: true,
        ),
      ],
    );
  }

  Future<CloudSyncState> _persist(CloudSyncState next) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode({
        'queue': [for (final q in next.queue) q.toJson()],
        'conflicts': [for (final c in next.conflicts) c.toJson()],
        'devices': [for (final d in next.devices) d.toJson()],
        'conflictStrategy': next.conflictStrategy.name,
        'lastSyncedAtMs': next.lastSyncedAtMs,
        'lastResultMessage': next.lastResultMessage,
        'oauth': next.oauth.toJson(),
      }),
    );
    return next;
  }

  @override
  Future<CloudSyncState> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return _persist(_initialState());
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return await _persist(_initialState());
      List<T> parseList<T>(Object? field, T? Function(Object?) parser) {
        if (field is! List) return const [];
        return [for (final item in field) ?parser(item)];
      }

      var devices = parseList(decoded['devices'], TrustedDevice.fromJson);
      if (devices.isEmpty) {
        devices = _initialState().devices;
      }
      return CloudSyncState(
        queue: parseList(decoded['queue'], SyncQueueItem.fromJson),
        conflicts: parseList(decoded['conflicts'], SyncConflict.fromJson),
        devices: devices,
        conflictStrategy: ConflictStrategy.parse(decoded['conflictStrategy']),
        lastSyncedAtMs: decoded['lastSyncedAtMs'] is int
            ? decoded['lastSyncedAtMs'] as int
            : 0,
        lastResultMessage: decoded['lastResultMessage'] is String
            ? decoded['lastResultMessage'] as String
            : '',
        oauth: CloudOAuthState.fromJson(decoded['oauth']),
      );
    } catch (_) {
      return _persist(_initialState());
    }
  }

  @override
  Future<CloudSyncState> enqueue(SyncQueueItem item) async {
    final current = await load();
    final filtered = [
      for (final existing in current.queue)
        if (!(existing.entityType == item.entityType &&
            existing.entityId == item.entityId))
          existing,
    ];
    return _persist(current.copyWith(queue: [item, ...filtered]));
  }

  @override
  Future<CloudSyncState> setConflictStrategy(ConflictStrategy strategy) async {
    final current = await load();
    return _persist(current.copyWith(conflictStrategy: strategy));
  }

  @override
  Future<CloudSyncState> resolveConflict(
    String conflictId,
    String choice,
  ) async {
    final current = await load();
    final remaining = [
      for (final c in current.conflicts)
        if (c.id != conflictId) c,
    ];
    return _persist(
      current.copyWith(
        conflicts: remaining,
        lastResultMessage: 'Resolved conflict keeping $choice copy.',
      ),
    );
  }

  @override
  Future<CloudSyncState> runSupabaseSync({
    required String supabaseUrl,
    required String supabaseAnonKey,
  }) async {
    final current = await load();
    final baseUrl = supabaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final key = supabaseAnonKey.trim();
    if (baseUrl.isEmpty || key.isEmpty) {
      throw const FormatException(
        'Configure a Supabase project URL and anon key first.',
      );
    }

    final activeDevice = current.devices.where((d) => d.isCurrent).firstOrNull;
    if (activeDevice != null && activeDevice.revoked) {
      throw const FormatException(
        'This device has been revoked from trusted devices.',
      );
    }

    String? accessToken;
    String userId = activeDevice?.id ?? 'device-current';
    final rawSession = await cloudVault.read(supabaseCredentialKey);
    if (rawSession != null && rawSession.trim().isNotEmpty) {
      try {
        final decodedSession = jsonDecode(rawSession);
        if (decodedSession is Map) {
          final tok = decodedSession['accessToken'];
          final uid = decodedSession['userId'];
          if (tok is String && tok.isNotEmpty) accessToken = tok;
          if (uid is String && uid.isNotEmpty) userId = uid;
        }
      } catch (_) {}
    }

    final httpClient = client ?? http.Client();
    final ownedClient = client == null;
    try {
      // Matches IReader's real Supabase `public.reading_progress` schema
      // (columns: user_id, book_id, last_chapter_slug, last_scroll_position, updated_at).
      final pullUri = Uri.parse('$baseUrl/rest/v1/reading_progress')
          .replace(queryParameters: {'user_id': 'eq.$userId', 'select': '*'});
      final pushUri = Uri.parse('$baseUrl/rest/v1/reading_progress')
          .replace(queryParameters: const {'on_conflict': 'user_id,book_id'});
      final headers = <String, String>{
        'apikey': key,
        'Authorization': 'Bearer ${accessToken ?? key}',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Prefer': 'resolution=merge-duplicates',
      };

      // 1. Pull remote state to detect conflicts against queued local mutations.
      final pullResponse = await httpClient
          .get(pullUri, headers: headers)
          .timeout(const Duration(seconds: 12));
      if (pullResponse.statusCode < 200 || pullResponse.statusCode >= 300) {
        throw FormatException(
          'Supabase sync failed (HTTP ${pullResponse.statusCode}). Sign in to your Supabase account in Community Hub if RLS is enabled.',
        );
      }

      final remoteByBook = <String, Map<String, Object?>>{};
      final decoded = jsonDecode(pullResponse.body);
      if (decoded is List) {
        for (final row in decoded) {
          if (row is Map) {
            final bookId = row['book_id'];
            if (bookId is String && bookId.isNotEmpty) {
              remoteByBook[bookId] = Map<String, Object?>.from(row);
            }
          }
        }
      }

      final remainingQueue = <SyncQueueItem>[];
      final nextConflicts = <SyncConflict>[...current.conflicts];
      var pushedCount = 0;

      // 2. Compare queued mutations against remote timestamps & push winners.
      for (final item in current.queue) {
        final remote = remoteByBook[item.entityId];
        final remoteTs = remote?['updated_at'] is num
            ? (remote!['updated_at'] as num).toInt()
            : 0;
        final remoteSummary = remote?['last_chapter_slug'] is String
            ? remote!['last_chapter_slug'] as String
            : '';

        if (remote != null &&
            remoteTs > 0 &&
            remoteSummary != item.summary &&
            remoteTs != item.updatedAtMs) {
          final conflict = SyncConflict(
            id: 'conflict-${item.id}',
            entityType: item.entityType,
            entityId: item.entityId,
            title: '${item.entityType} #${item.entityId}',
            localSummary: item.summary,
            remoteSummary: remoteSummary,
            localUpdatedAtMs: item.updatedAtMs,
            remoteUpdatedAtMs: remoteTs,
          );
          final winner = conflict.winner(current.conflictStrategy);
          if (winner == 'remote') {
            nextConflicts.removeWhere((c) => c.id == conflict.id);
            nextConflicts.add(conflict);
            continue;
          }
        }

        final pushResponse = await httpClient
            .post(
              pushUri,
              headers: headers,
              body: jsonEncode({
                'user_id': userId,
                'book_id': item.entityId,
                'last_chapter_slug': item.summary.isNotEmpty
                    ? item.summary
                    : item.entityType,
                'last_scroll_position': 0.0,
                'updated_at': item.updatedAtMs,
              }),
            )
            .timeout(const Duration(seconds: 12));
        if (pushResponse.statusCode >= 200 && pushResponse.statusCode < 300) {
          pushedCount++;
        } else {
          remainingQueue.add(
            item.copyWith(
              attempts: item.attempts + 1,
              lastError: 'HTTP ${pushResponse.statusCode}',
            ),
          );
        }
      }

      final now = _nowMs();
      final updatedDevices = [
        for (final d in current.devices)
          d.isCurrent ? d.copyWith(lastActiveAtMs: now) : d,
      ];
      return await _persist(
        current.copyWith(
          queue: remainingQueue,
          conflicts: nextConflicts,
          devices: updatedDevices,
          lastSyncedAtMs: now,
          lastResultMessage:
              'Synced $pushedCount item(s), pulled ${remoteByBook.length} remote record(s), ${nextConflicts.length} conflict(s).',
        ),
      );
    } finally {
      if (ownedClient) httpClient.close();
    }
  }

  @override
  Future<CloudSyncState> syncLibraryToSupabase({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required List<SyncedBookPayload> books,
    String? manifestJson,
  }) async {
    final current = await load();
    final baseUrl = supabaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final key = supabaseAnonKey.trim();
    if (baseUrl.isEmpty || key.isEmpty) {
      throw const FormatException(
        'Configure a Supabase project URL and anon key first.',
      );
    }
    final activeDevice = current.devices.where((d) => d.isCurrent).firstOrNull;
    if (activeDevice != null && activeDevice.revoked) {
      throw const FormatException(
        'This device has been revoked from trusted devices.',
      );
    }

    String? accessToken;
    String userId = activeDevice?.id ?? 'device-current';
    final rawSession = await cloudVault.read(supabaseCredentialKey);
    if (rawSession != null && rawSession.trim().isNotEmpty) {
      try {
        final decodedSession = jsonDecode(rawSession);
        if (decodedSession is Map) {
          final tok = decodedSession['accessToken'];
          final uid = decodedSession['userId'];
          if (tok is String && tok.isNotEmpty) accessToken = tok;
          if (uid is String && uid.isNotEmpty) userId = uid;
        }
      } catch (_) {}
    }

    final httpClient = client ?? http.Client();
    final ownedClient = client == null;
    try {
      final headers = <String, String>{
        'apikey': key,
        'Authorization': 'Bearer ${accessToken ?? key}',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Prefer': 'resolution=merge-duplicates',
      };
      final booksUri = Uri.parse('$baseUrl/rest/v1/synced_books')
          .replace(queryParameters: const {'on_conflict': 'user_id,book_id'});

      var pushed = 0;
      for (final book in books) {
        final res = await httpClient
            .post(
              booksUri,
              headers: headers,
              body: jsonEncode({
                'user_id': userId,
                'book_id': book.bookId,
                'source_id': book.sourceId,
                'title': book.title,
                'book_url': book.bookUrl,
                'last_read': book.lastRead,
                'cover_url': book.coverUrl,
                'source_name': book.sourceName,
                'author': book.author,
                'description': book.description,
                'genres': book.genres,
                'status': book.status,
                'favorite': book.favorite,
              }),
            )
            .timeout(const Duration(seconds: 12));
        if (res.statusCode >= 200 && res.statusCode < 300) {
          pushed++;
        } else {
          throw FormatException(
            'Supabase synced_books upload failed (HTTP ${res.statusCode}).',
          );
        }
      }

      if (manifestJson != null && manifestJson.trim().isNotEmpty) {
        final manifestUri = Uri.parse('$baseUrl/rest/v1/sync_manifest')
            .replace(queryParameters: const {'on_conflict': 'user_id'});
        final manifestRes = await httpClient
            .post(
              manifestUri,
              headers: headers,
              body: jsonEncode({
                'user_id': userId,
                'manifest': jsonDecode(manifestJson),
                'updated_at': _nowMs(),
              }),
            )
            .timeout(const Duration(seconds: 12));
        if (manifestRes.statusCode < 200 || manifestRes.statusCode >= 300) {
          throw FormatException(
            'Supabase sync_manifest upload failed (HTTP ${manifestRes.statusCode}).',
          );
        }
      }

      final pullUri = Uri.parse('$baseUrl/rest/v1/synced_books')
          .replace(queryParameters: {'user_id': 'eq.$userId', 'select': '*'});
      final pullRes = await httpClient
          .get(pullUri, headers: headers)
          .timeout(const Duration(seconds: 12));
      var remoteCount = 0;
      if (pullRes.statusCode >= 200 && pullRes.statusCode < 300) {
        final decoded = jsonDecode(pullRes.body);
        if (decoded is List) remoteCount = decoded.length;
      }

      final now = _nowMs();
      final updatedDevices = [
        for (final d in current.devices)
          d.isCurrent ? d.copyWith(lastActiveAtMs: now) : d,
      ];
      return await _persist(
        current.copyWith(
          devices: updatedDevices,
          lastSyncedAtMs: now,
          lastResultMessage:
              'Synced $pushed library book(s) to synced_books ($remoteCount remote total).',
        ),
      );
    } finally {
      if (ownedClient) httpClient.close();
    }
  }

  @override
  Future<CloudSyncState> registerDevice({
    required String name,
    required String platform,
  }) async {
    final trimmed = name.trim();
    if (trimmed.length < 2) {
      throw const FormatException(
        'Enter a device name (at least 2 characters).',
      );
    }
    final current = await load();
    final now = _nowMs();
    final device = TrustedDevice(
      id: 'device-$now',
      name: trimmed,
      platform: platform.trim().isEmpty ? 'Companion' : platform.trim(),
      fingerprint: _randomHex(12),
      addedAtMs: now,
      lastActiveAtMs: now,
    );
    return _persist(current.copyWith(devices: [...current.devices, device]));
  }

  @override
  Future<CloudSyncState> renameDevice(String deviceId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.length < 2) {
      throw const FormatException('Enter a valid device name.');
    }
    final current = await load();
    return _persist(
      current.copyWith(
        devices: [
          for (final d in current.devices)
            d.id == deviceId ? d.copyWith(name: trimmed) : d,
        ],
      ),
    );
  }

  @override
  Future<CloudSyncState> revokeDevice(String deviceId) async {
    final current = await load();
    final target = current.devices.where((d) => d.id == deviceId).firstOrNull;
    if (target == null) return current;
    if (target.isCurrent) {
      throw const FormatException(
        'Cannot revoke the currently active device from itself.',
      );
    }
    return _persist(
      current.copyWith(
        devices: [
          for (final d in current.devices)
            d.id == deviceId ? d.copyWith(revoked: true) : d,
        ],
      ),
    );
  }

  @override
  Future<CloudSyncState> saveGoogleOAuthConfig({
    required String clientId,
    String? accountLabel,
  }) async {
    final current = await load();
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleClientId: clientId.trim(),
          googleAccountLabel: accountLabel?.trim(),
        ),
      ),
    );
  }

  @override
  Future<CloudSyncState> beginGoogleOAuth() async {
    final current = await load();
    if (current.oauth.googleClientId.trim().isEmpty) {
      throw const FormatException(
        'Enter your Google OAuth Client ID before starting authorization.',
      );
    }
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(pendingStateToken: _randomHex(24)),
      ),
    );
  }

  @override
  Future<CloudSyncState> completeOAuthCallback(String rawCallbackUri) async {
    final current = await load();
    final result = current.oauth.verifyCallbackUri(rawCallbackUri);
    if (!result.ok) {
      throw FormatException(result.message);
    }
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: true,
          pendingStateToken: '',
          lastCallbackSummary: result.message,
        ),
      ),
    );
  }

  @override
  Future<CloudSyncState> exchangeGoogleOAuthCode({
    required String code,
    String? clientSecret,
  }) async {
    final current = await load();
    final clientId = current.oauth.googleClientId.trim();
    if (clientId.isEmpty) {
      throw const FormatException(
        'Enter your Google OAuth Client ID before exchanging an authorization code.',
      );
    }
    final tokens = await _driveClient.exchangeAuthCode(
      clientId: clientId,
      code: code,
      redirectUri: CloudOAuthState.callbackUri,
      clientSecret: clientSecret,
    );
    await cloudVault.replace(
      driveCredentialKey,
      _encodeGoogleTokens(
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
      ),
    );
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: true,
          hasGoogleAccessToken: tokens.accessToken.isNotEmpty,
          hasGoogleRefreshToken: tokens.refreshToken.isNotEmpty,
          pendingStateToken: '',
          lastCallbackSummary:
              'Connected to Google Drive (expires in ${tokens.expiresIn}s).',
        ),
      ),
    );
  }

  @override
  Future<CloudSyncState> saveGoogleAccessToken({
    required String accessToken,
    String? refreshToken,
  }) async {
    final trimmed = accessToken.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Enter a Google Drive OAuth access token.');
    }
    final existing = await _loadGoogleTokens();
    final nextRefresh = refreshToken != null
        ? refreshToken.trim()
        : existing.refreshToken;
    await cloudVault.replace(
      driveCredentialKey,
      _encodeGoogleTokens(accessToken: trimmed, refreshToken: nextRefresh),
    );
    final current = await load();
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: true,
          hasGoogleAccessToken: true,
          hasGoogleRefreshToken: nextRefresh.isNotEmpty,
          lastCallbackSummary: 'Google Drive access token saved.',
        ),
      ),
    );
  }

  @override
  Future<CloudSyncState> refreshGoogleDriveToken({String? clientSecret}) async {
    final clientId = (await load()).oauth.googleClientId.trim();
    final expected = await cloudVault.read(driveCredentialKey);
    final tokens = _decodeGoogleTokens(expected);
    if (clientId.isEmpty || tokens.refreshToken.isEmpty) {
      throw const FormatException(
        'Google Client ID and refresh token are required to refresh access.',
      );
    }
    final ({String accessToken, int expiresIn}) refreshed;
    try {
      refreshed = await _driveClient.refreshAccessToken(
        clientId: clientId,
        refreshToken: tokens.refreshToken,
        clientSecret: clientSecret,
      );
    } on _InvalidDriveGrant catch (error) {
      if (!await cloudVault.replaceIfUnchanged(
        driveCredentialKey,
        expected,
        null,
      )) {
        return load();
      }
      return _disconnectedDriveState(error.message);
    }
    final updated = _encodeGoogleTokens(
      accessToken: refreshed.accessToken,
      refreshToken: tokens.refreshToken,
    );
    if (!await cloudVault.replaceIfUnchanged(
      driveCredentialKey,
      expected,
      updated,
    )) {
      return load();
    }
    final current = await load();
    if (await cloudVault.read(driveCredentialKey) != updated) return load();
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: true,
          hasGoogleAccessToken: true,
          hasGoogleRefreshToken: true,
          lastCallbackSummary:
              'Refreshed Google Drive access token (${refreshed.expiresIn}s).',
        ),
      ),
    );
  }

  @override
  Future<List<GoogleDriveBackupFile>> listGoogleDriveBackups() async {
    final tokens = await _loadGoogleTokens();
    if (tokens.accessToken.isEmpty) {
      throw const FormatException(
        'Connect Google Drive with an access token before listing backups.',
      );
    }
    final files = await _driveClient.listAppDataBackups(tokens.accessToken);
    return [
      for (final file in files)
        GoogleDriveBackupFile(id: file.id, name: file.name),
    ];
  }

  @override
  Future<String> uploadGoogleDriveBackup({
    required String fileName,
    required List<int> bytes,
  }) async {
    final tokens = await _loadGoogleTokens();
    if (tokens.accessToken.isEmpty) {
      throw const FormatException(
        'Connect Google Drive with an access token before uploading a backup.',
      );
    }
    return _driveClient.uploadAppDataBackup(
      accessToken: tokens.accessToken,
      fileName: fileName,
      bytes: bytes,
    );
  }

  @override
  Future<Uint8List> downloadGoogleDriveBackup(String fileId) async {
    final tokens = await _loadGoogleTokens();
    if (tokens.accessToken.isEmpty) {
      throw const FormatException(
        'Connect Google Drive with an access token before downloading a backup.',
      );
    }
    return _driveClient.downloadAppDataBackup(
      accessToken: tokens.accessToken,
      fileId: fileId,
    );
  }

  @override
  Future<void> deleteGoogleDriveBackup(String fileId) async {
    final tokens = await _loadGoogleTokens();
    if (tokens.accessToken.isEmpty) {
      throw const FormatException(
        'Connect Google Drive with an access token before deleting a backup.',
      );
    }
    await _driveClient.deleteAppDataBackup(
      accessToken: tokens.accessToken,
      fileId: fileId,
    );
  }

  @override
  Future<CloudSyncState> disconnectGoogleDrive() async {
    await cloudVault.replace(driveCredentialKey, null);
    return _disconnectedDriveState('Disconnected Google Drive OAuth session.');
  }

  Future<CloudSyncState> _disconnectedDriveState(String message) async {
    final current = await load();
    if (await cloudVault.read(driveCredentialKey) != null) return load();
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: false,
          hasGoogleAccessToken: false,
          hasGoogleRefreshToken: false,
          pendingStateToken: '',
          lastCallbackSummary: message,
        ),
      ),
    );
  }
}

final class _InvalidDriveGrant extends FormatException {
  const _InvalidDriveGrant()
    : super('Google Drive authorization expired. Connect again.');
}

/// Real Google Drive `appDataFolder` backup client supporting OAuth2 token
/// exchange/refresh plus full `.nrb` upload, download, list, and delete
/// (never ships embedded OAuth secrets).
final class GoogleDriveBackupClient {
  GoogleDriveBackupClient({this.client, Uri? baseUri, Uri? oauthBaseUri})
    : _baseUri = baseUri ?? Uri.parse('https://www.googleapis.com'),
      _oauthBaseUri =
          oauthBaseUri ?? Uri.parse('https://oauth2.googleapis.com');

  final http.Client? client;
  final Uri _baseUri;
  final Uri _oauthBaseUri;

  Future<({String accessToken, String refreshToken, int expiresIn})>
  exchangeAuthCode({
    required String clientId,
    required String code,
    required String redirectUri,
    String? clientSecret,
  }) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      final response = await httpClient
          .post(
            _oauthBaseUri.replace(path: '/token'),
            headers: const {
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: {
              'grant_type': 'authorization_code',
              'client_id': clientId.trim(),
              if (clientSecret != null && clientSecret.trim().isNotEmpty)
                'client_secret': clientSecret.trim(),
              'code': code.trim(),
              'redirect_uri': redirectUri.trim(),
            },
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Google OAuth code exchange failed (HTTP ${response.statusCode}).',
        );
      }
      final body = jsonDecode(response.body);
      if (body is! Map || body['access_token'] is! String) {
        throw const FormatException('Missing access_token in Google response.');
      }
      return (
        accessToken: body['access_token'] as String,
        refreshToken: body['refresh_token'] is String
            ? body['refresh_token'] as String
            : '',
        expiresIn: body['expires_in'] is num
            ? (body['expires_in'] as num).toInt()
            : 3600,
      );
    } finally {
      if (owned) httpClient.close();
    }
  }

  Future<({String accessToken, int expiresIn})> refreshAccessToken({
    required String clientId,
    required String refreshToken,
    String? clientSecret,
  }) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      final response = await httpClient
          .post(
            _oauthBaseUri.replace(path: '/token'),
            headers: const {
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: {
              'grant_type': 'refresh_token',
              'client_id': clientId.trim(),
              if (clientSecret != null && clientSecret.trim().isNotEmpty)
                'client_secret': clientSecret.trim(),
              'refresh_token': refreshToken.trim(),
            },
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 400) {
        final error = jsonDecode(response.body);
        if (error is Map && error['error'] == 'invalid_grant') {
          throw const _InvalidDriveGrant();
        }
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Google OAuth token refresh failed (HTTP ${response.statusCode}).',
        );
      }
      final body = jsonDecode(response.body);
      if (body is! Map ||
          body['access_token'] is! String ||
          (body['access_token'] as String).trim().isEmpty) {
        throw const FormatException(
          'Missing access_token in refresh response.',
        );
      }
      return (
        accessToken: body['access_token'] as String,
        expiresIn: body['expires_in'] is num
            ? (body['expires_in'] as num).toInt()
            : 3600,
      );
    } finally {
      if (owned) httpClient.close();
    }
  }

  Future<List<({String id, String name})>> listAppDataBackups(
    String accessToken,
  ) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      final uri = _baseUri.replace(
        path: '/drive/v3/files',
        queryParameters: const {
          'spaces': 'appDataFolder',
          'fields': 'files(id,name)',
        },
      );
      final response = await httpClient
          .get(uri, headers: {'Authorization': 'Bearer $accessToken'})
          .timeout(const Duration(seconds: 12));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Drive list failed (HTTP ${response.statusCode}).',
        );
      }
      final body = jsonDecode(response.body);
      final files = body is Map ? body['files'] : null;
      if (files is! List) return const [];
      return [
        for (final entry in files)
          if (entry is Map && entry['id'] is String && entry['name'] is String)
            (id: entry['id'] as String, name: entry['name'] as String),
      ];
    } finally {
      if (owned) httpClient.close();
    }
  }

  /// Uploads raw `.nrb` backup bytes into Google Drive `appDataFolder` via
  /// multipart/related upload and returns the created remote file ID.
  Future<String> uploadAppDataBackup({
    required String accessToken,
    required String fileName,
    required List<int> bytes,
  }) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      const boundary = 'nextreader_nrb_boundary_7f3c9a';
      final metadata = jsonEncode({
        'name': fileName.trim().isEmpty ? 'nextreader-backup.nrb' : fileName,
        'parents': ['appDataFolder'],
      });
      final payload = BytesBuilder(copy: false)
        ..add(
          utf8.encode(
            '--$boundary\r\n'
            'Content-Type: application/json; charset=UTF-8\r\n\r\n'
            '$metadata\r\n'
            '--$boundary\r\n'
            'Content-Type: application/octet-stream\r\n\r\n',
          ),
        )
        ..add(bytes)
        ..add(utf8.encode('\r\n--$boundary--'));

      final uri = _baseUri.replace(
        path: '/upload/drive/v3/files',
        queryParameters: const {'uploadType': 'multipart', 'fields': 'id'},
      );
      final response = await httpClient
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $accessToken',
              'Content-Type': 'multipart/related; boundary=$boundary',
            },
            body: payload.takeBytes(),
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Drive upload failed (HTTP ${response.statusCode}).',
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map || decoded['id'] is! String) {
        throw const FormatException('Drive upload returned no file ID.');
      }
      return decoded['id'] as String;
    } finally {
      if (owned) httpClient.close();
    }
  }

  /// Downloads raw `.nrb` backup bytes for [fileId] from Google Drive.
  Future<Uint8List> downloadAppDataBackup({
    required String accessToken,
    required String fileId,
  }) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      final uri = _baseUri.replace(
        path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
        queryParameters: const {'alt': 'media'},
      );
      final response = await httpClient
          .get(uri, headers: {'Authorization': 'Bearer $accessToken'})
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Drive download failed (HTTP ${response.statusCode}).',
        );
      }
      return response.bodyBytes;
    } finally {
      if (owned) httpClient.close();
    }
  }

  Future<void> deleteAppDataBackup({
    required String accessToken,
    required String fileId,
  }) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      final uri = _baseUri.replace(
        path: '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      );
      final response = await httpClient
          .delete(uri, headers: {'Authorization': 'Bearer $accessToken'})
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw FormatException(
          'Drive delete failed (HTTP ${response.statusCode}).',
        );
      }
    } finally {
      if (owned) httpClient.close();
    }
  }
}
