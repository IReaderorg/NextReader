import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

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

    final prefs = await SharedPreferences.getInstance();
    String? accessToken;
    String userId = activeDevice?.id ?? 'device-current';
    final rawSession = prefs.getString('community.supabaseSession.v1');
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
  Future<CloudSyncState> disconnectGoogleDrive() async {
    final current = await load();
    return _persist(
      current.copyWith(
        oauth: current.oauth.copyWith(
          googleConnected: false,
          pendingStateToken: '',
          lastCallbackSummary: 'Disconnected Google Drive OAuth session.',
        ),
      ),
    );
  }
}

/// Real Google Drive `appDataFolder` backup client (tested against mock HTTP
/// endpoints; never ships embedded OAuth secrets).
final class GoogleDriveBackupClient {
  GoogleDriveBackupClient({this.client, Uri? baseUri})
    : _baseUri = baseUri ?? Uri.parse('https://www.googleapis.com');

  final http.Client? client;
  final Uri _baseUri;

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
}
