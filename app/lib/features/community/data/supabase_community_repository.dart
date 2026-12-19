import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../platform/cloud_credentials.dart';
import '../../storage/domain/sync_config.dart';
import '../domain/community_models.dart';
import '../domain/community_repository.dart';

/// Real remote [CommunityRepository] matching IReader's exact Supabase 1-project
/// and 7-project schema, PostgREST queries, RPC functions, official GitHub
/// plugin repository index, and live Discord guild widget.
///
/// Zero demo/seeded rows exist anywhere in this implementation.
final class SupabaseCommunityRepository implements CommunityRepository {
  SupabaseCommunityRepository({
    required this.syncConfigStore,
    this.client,
    int Function()? nowMs,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final SyncConnectionStore syncConfigStore;
  final http.Client? client;
  final int Function() _nowMs;

  CloudProfile? _profileCache;

  Future<T> _withClient<T>(
    Future<T> Function(http.Client httpClient) fn,
  ) async {
    final httpClient = client ?? http.Client();
    final owned = client == null;
    try {
      return await fn(httpClient);
    } finally {
      if (owned) httpClient.close();
    }
  }

  Future<SyncConnections> _connections() async {
    try {
      return await syncConfigStore.connections();
    } on SyncConfigFailure catch (failure, stack) {
      Error.throwWithStackTrace(
        CommunityBackendException(
          failure.issue == SyncConfigIssue.review
              ? 'syncConfig.review'
              : 'syncConfig.storage',
        ),
        stack,
      );
    }
  }

  SyncEndpoint _endpoint(
    SyncConnections config,
    SyncProject project, {
    bool publicRead = false,
  }) {
    final endpoint = config.projects[project];
    if (endpoint == null) {
      throw const CommunityBackendException('syncConfig.unconfigured');
    }
    if (!publicRead && !endpoint.acceptsSession) {
      throw const CommunityBackendException('syncConfig.origin');
    }
    return endpoint;
  }

  SyncProject _projectForTable(String table) => switch (table) {
    'users' ||
    'spirit_stone_transactions' ||
    'achievement_definitions' ||
    'user_achievements' ||
    'user_titles' ||
    'developer_plugins' ||
    'plugin_purchases' ||
    'plugin_access_grants' ||
    'glossary_entries' ||
    'community_glossaries' => SyncProject.auth,
    'reading_progress' => SyncProject.reading,
    'sync_manifest' ||
    'synced_books' ||
    'synced_chapters' ||
    'character_art' ||
    'character_art_likes' ||
    'character_art_reports' => SyncProject.library,
    'book_reviews' => SyncProject.bookReviews,
    'chapter_reviews' => SyncProject.chapterReviews,
    'badges' || 'user_badges' || 'payment_proofs' => SyncProject.badges,
    'leaderboard' ||
    'community_books' ||
    'community_chapters' ||
    'chapter_reports' ||
    'chapter_ratings' ||
    'community_announcements' => SyncProject.analytics,
    _ => SyncProject.auth,
  };

  SyncProject _projectForRpc(String functionName) {
    final lower = functionName.toLowerCase();
    if (lower.contains('donation_leaderboard') ||
        lower.contains('leaderboard') ||
        lower.contains('rate_chapter') ||
        lower.contains('book_view')) {
      return SyncProject.analytics;
    }
    if (lower.contains('badge')) return SyncProject.badges;
    if (lower.contains('art_likes') || lower.contains('pending_art')) {
      return SyncProject.library;
    }
    return SyncProject.auth;
  }

  Future<SupabaseAuthSession?> _loadSession(SyncConnections config) async =>
      _decodeSession(await cloudVault.read(supabaseCredentialKey), config);

  SupabaseAuthSession? _decodeSession(String? raw, SyncConnections config) {
    if (raw == null ||
        raw.trim().isEmpty ||
        !config.projects.containsKey(SyncProject.auth)) {
      return null;
    }
    try {
      final session = SupabaseAuthSession.fromJson(jsonDecode(raw));
      // A legacy or changed project needs a new sign-in. Never send its
      // refresh token to the newly configured authentication endpoint.
      final auth = _endpoint(config, SyncProject.auth);
      return session?.projectUrl == auth.url ? session : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveSession(SupabaseAuthSession? session) async {
    await cloudVault.replace(
      supabaseCredentialKey,
      session == null ? null : jsonEncode(session.toJson()),
    );
  }

  // Several screens can request a profile together. A refresh token may
  // rotate on use, so only one request may use the same saved session.
  static final _refreshes = <(String, String), Future<SupabaseAuthSession?>>{};

  Future<SupabaseAuthSession?> _ensureFreshSession(
    SyncConnections config,
  ) async {
    if (!config.projects.containsKey(SyncProject.auth)) return null;
    final raw = await cloudVault.read(supabaseCredentialKey);
    if (raw == null) return null;
    final current = _decodeSession(raw, config);
    if (current == null) return null;
    if (!current.isExpiredAt(_nowMs())) return current;
    if (current.refreshToken.isEmpty) return null;
    final auth = _endpoint(config, SyncProject.auth);
    final key = (auth.url, raw);
    return _refreshes.putIfAbsent(
      key,
      () => _refreshSession(auth, current, raw).whenComplete(() {
        _refreshes.remove(key);
      }),
    );
  }

  Future<SupabaseAuthSession?> _refreshSession(
    SyncEndpoint auth,
    SupabaseAuthSession current,
    String expected,
  ) async {
    SupabaseAuthSession? refreshed;
    try {
      final response = await _withClient(
        (httpClient) => httpClient
            .post(
              Uri.parse('${auth.url}/auth/v1/token?grant_type=refresh_token'),
              headers: {
                'apikey': auth.anonKey,
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'refresh_token': current.refreshToken}),
            )
            .timeout(const Duration(seconds: 12)),
      );
      if (response.statusCode == 400 || response.statusCode == 401) {
        final body = jsonDecode(response.body);
        if (body is! Map) return null;
        final code = body['error_code'] ?? body['code'];
        if (code != 'refresh_token_not_found' &&
            code != 'refresh_token_already_used' &&
            code != 'session_not_found') {
          return null;
        }
      } else if (response.statusCode >= 200 && response.statusCode < 300) {
        refreshed = _parseAuthSession(
          response.body,
          projectUrl: auth.url,
          fallbackRefreshToken: current.refreshToken,
        );
        if (refreshed == null || refreshed.userId != current.userId) {
          return null;
        }
      } else {
        return null;
      }
    } on Exception {
      // A timeout, lost connection or malformed reply can be retried.
      return null;
    }
    final applied = await cloudVault.replaceIfUnchanged(
      supabaseCredentialKey,
      expected,
      refreshed == null ? null : jsonEncode(refreshed.toJson()),
    );
    if (!applied) return null;
    if (refreshed == null) _profileCache = null;
    return refreshed;
  }

  SupabaseAuthSession? _parseAuthSession(
    String body, {
    required String projectUrl,
    String fallbackRefreshToken = '',
  }) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final accessToken = decoded['access_token'];
    final user = decoded['user'];
    if (accessToken is! String || accessToken.isEmpty || user is! Map) {
      return null;
    }
    final userId = user['id'];
    if (userId is! String || userId.isEmpty) return null;
    final expiresIn = decoded['expires_in'];
    final expiresAt = decoded['expires_at'];
    final expiresAtMs = expiresAt is num
        ? expiresAt.toInt() * 1000
        : (expiresIn is num ? _nowMs() + expiresIn.toInt() * 1000 : 0);
    final refreshToken = decoded['refresh_token'];
    return SupabaseAuthSession(
      projectUrl: projectUrl,
      accessToken: accessToken,
      refreshToken: refreshToken is String && refreshToken.isNotEmpty
          ? refreshToken
          : fallbackRefreshToken,
      userId: userId,
      email: user['email'] is String ? user['email'] as String : '',
      expiresAtMs: expiresAtMs,
    );
  }

  Map<String, String> _restHeaders(
    SyncEndpoint endpoint, {
    String? accessToken,
    String? prefer,
  }) => {
    'apikey': endpoint.anonKey,
    'Authorization':
        'Bearer ${endpoint.acceptsSession ? accessToken ?? endpoint.anonKey : endpoint.anonKey}',
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    if (prefer != null && prefer.isNotEmpty) 'Prefer': prefer,
  };

  String _extractErrorMessage(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final msg =
            decoded['error_description'] ??
            decoded['msg'] ??
            decoded['message'] ??
            decoded['error'] ??
            decoded['hint'];
        if (msg is String && msg.trim().isNotEmpty) {
          return '$msg (HTTP $statusCode)';
        }
      }
    } catch (_) {}
    final trimmed = body.trim();
    if (trimmed.isNotEmpty && trimmed.length < 180) {
      return '$trimmed (HTTP $statusCode)';
    }
    return 'Supabase request failed (HTTP $statusCode).';
  }

  Future<List<Object?>> _select(
    SyncConnections config,
    String table, {
    Map<String, String> filters = const {},
    String columns = '*',
    String? orderBy,
    bool ascending = false,
    int? limit,
    int? offset,
    bool publicRead = false,
    String? accessToken,
  }) async {
    final ep = _endpoint(
      config,
      _projectForTable(table),
      publicRead: publicRead,
    );
    final params = <String, String>{'select': columns};
    for (final entry in filters.entries) {
      params[entry.key] = entry.value.contains('.')
          ? entry.value
          : 'eq.${entry.value}';
    }
    if (orderBy != null && orderBy.isNotEmpty) {
      params['order'] = '$orderBy.${ascending ? 'asc' : 'desc'}';
    }
    if (limit != null) params['limit'] = '$limit';
    if (offset != null) params['offset'] = '$offset';

    final uri = Uri.parse('${ep.url}/rest/v1/$table')
        .replace(queryParameters: params);
    return _withClient((httpClient) async {
      final response = await httpClient
          .get(uri, headers: _restHeaders(ep, accessToken: accessToken))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      if (response.body.trim().isEmpty) return const [];
      final decoded = jsonDecode(response.body);
      if (decoded is List) return decoded;
      if (decoded is Map) return [decoded];
      return const [];
    });
  }

  Future<Object?> _insert(
    SyncConnections config,
    String table,
    Map<String, Object?> payload, {
    String? accessToken,
    bool returning = true,
    String? onConflict,
  }) async {
    final ep = _endpoint(config, _projectForTable(table));
    final uri = Uri.parse('${ep.url}/rest/v1/$table').replace(
      queryParameters: onConflict != null ? {'on_conflict': onConflict} : null,
    );
    final preferParts = <String>[
      if (onConflict != null) 'resolution=merge-duplicates',
      if (returning) 'return=representation' else 'return=minimal',
    ];
    return _withClient((httpClient) async {
      final response = await httpClient
          .post(
            uri,
            headers: _restHeaders(
              ep,
              accessToken: accessToken,
              prefer: preferParts.join(','),
            ),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      if (!returning || response.body.trim().isEmpty) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is List) return decoded.isNotEmpty ? decoded.first : null;
      return decoded;
    });
  }

  Future<Object?> _patch(
    SyncConnections config,
    String table, {
    required Map<String, String> filters,
    required Map<String, Object?> payload,
    String? accessToken,
    bool returning = false,
  }) async {
    final ep = _endpoint(config, _projectForTable(table));
    final params = <String, String>{
      for (final e in filters.entries)
        e.key: e.value.contains('.') ? e.value : 'eq.${e.value}',
    };
    final uri = Uri.parse('${ep.url}/rest/v1/$table')
        .replace(queryParameters: params);
    return _withClient((httpClient) async {
      final response = await httpClient
          .patch(
            uri,
            headers: _restHeaders(
              ep,
              accessToken: accessToken,
              prefer: returning ? 'return=representation' : 'return=minimal',
            ),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      if (!returning || response.body.trim().isEmpty) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is List) return decoded.isNotEmpty ? decoded.first : null;
      return decoded;
    });
  }

  Future<void> _delete(
    SyncConnections config,
    String table, {
    required Map<String, String> filters,
    String? accessToken,
  }) async {
    final ep = _endpoint(config, _projectForTable(table));
    final params = <String, String>{
      for (final e in filters.entries)
        e.key: e.value.contains('.') ? e.value : 'eq.${e.value}',
    };
    final uri = Uri.parse('${ep.url}/rest/v1/$table')
        .replace(queryParameters: params);
    await _withClient((httpClient) async {
      final response = await httpClient
          .delete(uri, headers: _restHeaders(ep, accessToken: accessToken))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
    });
  }

  Future<Object?> _rpc(
    SyncConnections config,
    String functionName, {
    Map<String, Object?> params = const {},
    bool publicRead = false,
    String? accessToken,
  }) async {
    final ep = _endpoint(
      config,
      _projectForRpc(functionName),
      publicRead: publicRead,
    );
    final uri = Uri.parse('${ep.url}/rest/v1/rpc/$functionName');
    return _withClient((httpClient) async {
      final response = await httpClient
          .post(
            uri,
            headers: _restHeaders(ep, accessToken: accessToken),
            body: jsonEncode(params),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      if (response.body.trim().isEmpty) return null;
      return jsonDecode(response.body);
    });
  }

  Future<SupabaseAuthSession> _requireSession(SyncConnections config) async {
    final session = await _ensureFreshSession(config);
    if (session == null) {
      throw const CommunityBackendException(
        'syncConfig.signIn',
        statusCode: 401,
      );
    }
    return session;
  }

  Future<DiscordLiveStatus?> _fetchDiscordWidget() async {
    try {
      return await _withClient((httpClient) async {
        final response = await httpClient
            .get(Uri.parse(SyncConfig.defaultDiscordWidgetUrl))
            .timeout(const Duration(seconds: 6));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          return null;
        }
        final decoded = jsonDecode(response.body);
        if (decoded is! Map) return null;
        final online = decoded['presence_count'];
        if (online is! num) return null;
        return DiscordLiveStatus(
          guildName: decoded['name'] is String
              ? decoded['name'] as String
              : 'IReader Discord',
          onlineCount: online.toInt(),
          inviteUrl: decoded['instant_invite'] is String
              ? decoded['instant_invite'] as String
              : '',
        );
      });
    } catch (_) {
      return null;
    }
  }

  Future<List<UserBadgeItem>> _fetchUserBadges(
    SyncConnections config,
    String userId, {
    String? accessToken,
  }) async {
    try {
      final rpcRes = await _rpc(
        config,
        'get_user_badges',
        params: {'p_user_id': userId},
        accessToken: accessToken,
      );
      if (rpcRes is List) {
        return [for (final row in rpcRes) ?UserBadgeItem.fromSupabaseJson(row)];
      }
    } catch (_) {}
    try {
      final rows = await _select(
        config,
        'user_badges',
        filters: {'user_id': userId},
        columns: '*,badges!inner(id,name,description,icon,category,rarity,image_url,type)',
        accessToken: accessToken,
      );
      return [for (final row in rows) ?UserBadgeItem.fromSupabaseJson(row)];
    } catch (_) {
      return const [];
    }
  }

  Future<bool?> _checkServerAdmin(
    SyncConnections config,
    String userId,
    String accessToken,
  ) async {
    try {
      final res = await _rpc(
        config,
        'is_user_admin',
        params: {'p_user_id': userId},
        accessToken: accessToken,
      );
      if (res is bool) return res;
      if (res is String) return res.toLowerCase() == 'true';
    } catch (_) {}
    return null;
  }

  Future<CloudProfile> _hydrateProfile(
    SyncConnections config,
    SupabaseAuthSession session,
  ) async {
    final rows = await _select(
      config,
      'users',
      filters: {'id': session.userId},
      limit: 1,
      accessToken: session.accessToken,
    );
    final badges = await _fetchUserBadges(
      config,
      session.userId,
      accessToken: session.accessToken,
    );
    final serverAdmin = await _checkServerAdmin(
      config,
      session.userId,
      session.accessToken,
    );
    final profile = rows.isNotEmpty
        ? CloudProfile.fromSupabaseJson(
            rows.first,
            adminOverride: serverAdmin,
            badges: badges,
          )
        : null;
    if (profile != null) {
      _profileCache = profile;
      return profile;
    }
    final fallback = CloudProfile(
      id: session.userId,
      email: session.email,
      username: session.email.contains('@')
          ? session.email.split('@').first
          : 'Reader',
      isAdmin: serverAdmin ?? false,
      badges: badges,
    );
    _profileCache = fallback;
    return fallback;
  }

  // ---- Hub & Auth ----

  @override
  Future<CommunityHubSnapshot> loadHubOverview() async {
    final config = await _connections();
    final discordFuture = _fetchDiscordWidget();

    if (!config.projects.containsKey(SyncProject.auth)) {
      return CommunityHubSnapshot(
        supabaseConfigured: false,
        supabaseUrl: '',
        discordStatus: await discordFuture,
      );
    }

    CloudProfile? profile;
    List<CommunityAnnouncementItem> announcements = const [];
    String? errorMessage;

    try {
      final session = await _ensureFreshSession(config);
      if (session != null) {
        profile = await _hydrateProfile(config, session);
        if (config.projects.values.any(
          (endpoint) => !endpoint.acceptsSession,
        )) {
          errorMessage = 'syncConfig.origin';
        }
      }
    } on CommunityBackendException catch (err) {
      errorMessage = err.message;
    } catch (_) {
      errorMessage = 'syncConfig.community';
    }

    try {
      final session = await _loadSession(config);
      final rows = await _select(
        config,
        'community_announcements',
        orderBy: 'posted_at',
        ascending: false,
        limit: 10,
        publicRead: true,
        accessToken: session?.accessToken,
      );
      announcements = [
        for (final row in rows)
          ?CommunityAnnouncementItem.fromSupabaseJson(row),
      ];
    } catch (_) {
      // Optional table (Migration 001); keep empty when unavailable.
    }

    return CommunityHubSnapshot(
      supabaseConfigured: true,
      supabaseUrl: _endpoint(config, SyncProject.auth).url,
      profile: profile,
      discordStatus: await discordFuture,
      announcements: announcements,
      errorMessage: errorMessage,
    );
  }

  @override
  Future<CloudProfile?> getCurrentProfile({bool forceRefresh = false}) async {
    final config = await _connections();
    if (!config.projects.containsKey(SyncProject.auth)) return null;
    final session = await _ensureFreshSession(config);
    if (session == null) {
      _profileCache = null;
      return null;
    }
    if (!forceRefresh &&
        _profileCache != null &&
        _profileCache!.id == session.userId) {
      return _profileCache;
    }
    return _hydrateProfile(config, session);
  }

  @override
  Future<CloudProfile> signIn({
    required String email,
    required String password,
  }) async {
    final emailErr = CommunityValidators.validateEmail(email);
    if (emailErr != null) throw CommunityBackendException(emailErr);
    final passErr = CommunityValidators.validatePassword(password);
    if (passErr != null) throw CommunityBackendException(passErr);

    final config = await _connections();
    final auth = _endpoint(config, SyncProject.auth);

    final session = await _withClient((httpClient) async {
      final response = await httpClient
          .post(
            Uri.parse('${auth.url}/auth/v1/token?grant_type=password'),
            headers: {
              'apikey': auth.anonKey,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'email': email.trim(), 'password': password}),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      final parsed = _parseAuthSession(response.body, projectUrl: auth.url);
      if (parsed == null) {
        throw const CommunityBackendException(
          'Sign-in succeeded but Supabase returned no active session.',
        );
      }
      return parsed;
    });

    await _saveSession(session);
    return _hydrateProfile(config, session);
  }

  @override
  Future<CloudProfile?> signUp({
    required String email,
    required String password,
    String username = '',
  }) async {
    final emailErr = CommunityValidators.validateEmail(email);
    if (emailErr != null) throw CommunityBackendException(emailErr);
    final passErr = CommunityValidators.validatePassword(password);
    if (passErr != null) throw CommunityBackendException(passErr);
    final userErr = CommunityValidators.validateUsername(username);
    if (userErr != null) throw CommunityBackendException(userErr);

    final config = await _connections();
    final auth = _endpoint(config, SyncProject.auth);

    final session = await _withClient((httpClient) async {
      final response = await httpClient
          .post(
            Uri.parse('${auth.url}/auth/v1/signup'),
            headers: {
              'apikey': auth.anonKey,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'email': email.trim(), 'password': password}),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      return _parseAuthSession(response.body, projectUrl: auth.url);
    });

    // If email confirmation is required, Supabase returns a user without a session.
    if (session == null) return null;

    await _saveSession(session);
    final cleanUsername = username.trim();
    await _insert(
      config,
      'users',
      {
        'id': session.userId,
        'email': email.trim(),
        if (cleanUsername.isNotEmpty) 'username': cleanUsername,
        'is_supporter': false,
      },
      accessToken: session.accessToken,
      onConflict: 'id',
      returning: true,
    );
    return _hydrateProfile(config, session);
  }

  @override
  Future<void> signOut() async {
    final config = await _connections();
    final session = await _loadSession(config);
    _profileCache = null;
    await _saveSession(null);
    if (session == null || !config.projects.containsKey(SyncProject.auth)) {
      return;
    }
    try {
      final auth = _endpoint(config, SyncProject.auth);
      await _withClient((httpClient) async {
        await httpClient
            .post(
              Uri.parse('${auth.url}/auth/v1/logout'),
              headers: {
                'apikey': auth.anonKey,
                'Authorization': 'Bearer ${session.accessToken}',
              },
            )
            .timeout(const Duration(seconds: 8));
      });
    } catch (_) {}
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    final emailErr = CommunityValidators.validateEmail(email);
    if (emailErr != null) throw CommunityBackendException(emailErr);
    final config = await _connections();
    final auth = _endpoint(config, SyncProject.auth);
    await _withClient((httpClient) async {
      final response = await httpClient
          .post(
            Uri.parse('${auth.url}/auth/v1/recover'),
            headers: {
              'apikey': auth.anonKey,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'email': email.trim()}),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          _extractErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
    });
  }

  @override
  Future<CloudProfile> updateProfile({
    String? username,
    String? displayName,
    String? bio,
    String? ethWalletAddress,
  }) async {
    if (username != null) {
      final err = CommunityValidators.validateUsername(username);
      if (err != null) throw CommunityBackendException(err);
    }
    if (ethWalletAddress != null) {
      final err = CommunityValidators.validateEthWallet(ethWalletAddress);
      if (err != null) throw CommunityBackendException(err);
    }

    final config = await _connections();
    final session = await _requireSession(config);
    final payload = <String, Object?>{
      if (username != null && username.trim().isNotEmpty)
        'username': username.trim(),
      if (displayName != null) 'display_name': displayName.trim(),
      if (bio != null) 'bio': bio.trim(),
      if (ethWalletAddress != null)
        'eth_wallet_address': ethWalletAddress.trim().isEmpty
            ? null
            : ethWalletAddress.trim(),
    };
    if (payload.isEmpty) return _hydrateProfile(config, session);

    await _patch(
      config,
      'users',
      filters: {'id': session.userId},
      payload: payload,
      accessToken: session.accessToken,
      returning: false,
    );
    return _hydrateProfile(config, session);
  }

  // ---- Online Leaderboards ----

  @override
  Future<List<LeaderboardEntry>> fetchReadingLeaderboard({
    int limit = 50,
    int offset = 0,
  }) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final rows = await _select(
      config,
      'leaderboard',
      orderBy: 'total_reading_time_minutes',
      ascending: false,
      limit: limit,
      offset: offset,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [
      for (final (i, row) in rows.indexed)
        ?LeaderboardEntry.fromSupabaseJson(
          row,
          rank: offset + i + 1,
          currentUserId: session?.userId,
        ),
    ];
  }

  @override
  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  }) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final res = await _rpc(
      config,
      'get_donation_leaderboard',
      params: {'p_limit': limit, 'p_offset': offset},
      publicRead: true,
      accessToken: session?.accessToken,
    );
    if (res is! List) return const [];
    return [
      for (final (i, row) in res.indexed)
        ?DonationLeaderboardEntry.fromSupabaseJson(
          row,
          rank: offset + i + 1,
          currentUserId: session?.userId,
        ),
    ];
  }

  @override
  Future<void> syncReadingStats({
    required int totalMinutes,
    required int totalChapters,
    required int booksCompleted,
    required int currentStreak,
    required int longestStreak,
  }) async {
    final config = await _connections();
    final session = await _requireSession(config);
    try {
      await _rpc(
        config,
        'sync_reading_stats',
        params: {
          'p_minutes': totalMinutes,
          'p_chapters': totalChapters,
          'p_books': booksCompleted,
          'p_streak': currentStreak,
          'p_longest': longestStreak,
          'p_avg_wpm': 0,
          'p_genres': 0,
        },
        accessToken: session.accessToken,
      );
      return;
    } on CommunityBackendException catch (err) {
      // Fallback to direct leaderboard upsert if Migration 001 RPC isn't installed.
      if (err.statusCode != 404) rethrow;
    }

    final profile = await _hydrateProfile(config, session);
    await _insert(
      config,
      'leaderboard',
      {
        'user_id': session.userId,
        'username': profile.effectiveName,
        'total_reading_time_minutes': totalMinutes,
        'total_chapters_read': totalChapters,
        'books_completed': booksCompleted,
        'reading_streak': currentStreak,
        'has_badge': profile.badges.isNotEmpty,
      },
      accessToken: session.accessToken,
      onConflict: 'user_id',
      returning: false,
    );
  }

  // ---- Community Stories (community_books & community_chapters) ----

  @override
  Future<List<CommunityBookItem>> fetchCommunityBooks({
    String? query,
    int limit = 50,
  }) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final filters = <String, String>{};
    final q = query?.trim() ?? '';
    if (q.isNotEmpty) {
      filters['or'] = '(title.ilike.*$q*,author.ilike.*$q*)';
    }
    final rows = await _select(
      config,
      'community_books',
      filters: filters,
      orderBy: 'last_updated',
      ascending: false,
      limit: limit,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [for (final row in rows) ?CommunityBookItem.fromSupabaseJson(row)];
  }

  @override
  Future<List<CommunityChapterItem>> fetchCommunityChapters(
    String bookId,
  ) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final rows = await _select(
      config,
      'community_chapters',
      filters: {'book_id': bookId},
      columns: 'id,book_id,name,number,language,translator_name,rating,rating_count,created_at',
      orderBy: 'number',
      ascending: true,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [
      for (final row in rows) ?CommunityChapterItem.fromSupabaseJson(row),
    ];
  }

  @override
  Future<String> fetchCommunityChapterContent(String chapterId) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final rows = await _select(
      config,
      'community_chapters',
      filters: {'id': chapterId},
      columns: 'content',
      limit: 1,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    if (rows.isEmpty || rows.first is! Map) {
      throw const CommunityBackendException('Chapter content not found.');
    }
    final content = (rows.first as Map)['content'];
    return content is String ? content : '';
  }

  @override
  Future<CommunityBookItem> publishCommunityBook({
    required String title,
    required String author,
    required String description,
    required List<String> genres,
    required String chapterTitle,
    required String chapterContent,
    String language = 'en',
  }) async {
    if (title.trim().length < 2) {
      throw const CommunityBackendException('Enter a book or story title.');
    }
    if (chapterContent.trim().length < 10) {
      throw const CommunityBackendException(
        'Enter at least 10 characters of chapter content.',
      );
    }

    final config = await _connections();
    final session = await _requireSession(config);
    final profile = await _hydrateProfile(config, session);
    final now = _nowMs();
    final cleanLang = language.trim().isEmpty ? 'en' : language.trim();

    final createdRaw = await _insert(
      config,
      'community_books',
      {
        'title': title.trim(),
        'author': author.trim().isEmpty ? profile.effectiveName : author.trim(),
        'description': description.trim(),
        'genres': genres,
        'status': 'Ongoing',
        'original_language': cleanLang,
        'available_languages': [cleanLang],
        'contributor_id': session.userId,
        'contributor_name': profile.effectiveName,
        'chapter_count': 1,
        'last_updated': now,
        'created_at': now,
      },
      accessToken: session.accessToken,
      returning: true,
    );

    final createdBook = CommunityBookItem.fromSupabaseJson(createdRaw);
    if (createdBook == null) {
      throw const CommunityBackendException(
        'Supabase did not return the created community_books record.',
      );
    }

    await _insert(
      config,
      'community_chapters',
      {
        'book_id': createdBook.id,
        'name': chapterTitle.trim().isEmpty ? 'Chapter 1' : chapterTitle.trim(),
        'number': 1.0,
        'content': chapterContent.trim(),
        'language': cleanLang,
        'translator_id': session.userId,
        'translator_name': profile.effectiveName,
        'created_at': now,
        'updated_at': now,
      },
      accessToken: session.accessToken,
      returning: false,
    );

    return createdBook;
  }

  @override
  Future<void> rateCommunityChapter({
    required String chapterId,
    required int rating,
  }) async {
    if (rating < 1 || rating > 5) {
      throw const CommunityBackendException('Rating must be between 1 and 5.');
    }
    final config = await _connections();
    final session = await _requireSession(config);
    await _rpc(
      config,
      'rate_chapter',
      params: {'p_chapter_id': chapterId, 'p_rating': rating},
      accessToken: session.accessToken,
    );
  }

  // ---- Character Art Gallery ----

  @override
  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({
    int limit = 50,
  }) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final rows = await _select(
      config,
      'character_art',
      filters: {'status': 'APPROVED'},
      orderBy: 'submitted_at',
      ascending: false,
      limit: limit,
      publicRead: true,
      accessToken: session?.accessToken,
    );

    final likedIds = <String>{};
    if (session != null) {
      try {
        final likes = await _select(
          config,
          'character_art_likes',
          filters: {'user_id': session.userId},
          columns: 'art_id',
          accessToken: session.accessToken,
        );
        for (final row in likes) {
          if (row is Map && row['art_id'] is String) {
            likedIds.add(row['art_id'] as String);
          }
        }
      } catch (_) {}
    }

    return [
      for (final row in rows)
        ?CharacterArtItem.fromSupabaseJson(row, likedIds: likedIds),
    ];
  }

  @override
  Future<CharacterArtItem> submitCharacterArt({
    required String characterName,
    required String bookTitle,
    required String imageUrl,
    String bookAuthor = '',
    String description = '',
    String aiModel = '',
    String prompt = '',
    List<String> tags = const [],
  }) async {
    if (characterName.trim().length < 2 || bookTitle.trim().length < 2) {
      throw const CommunityBackendException(
        'Enter both a character name and book title.',
      );
    }
    final urlErr = CommunityValidators.validateHttpsUrl(
      imageUrl,
      requiredField: true,
    );
    if (urlErr != null) throw CommunityBackendException(urlErr);

    final config = await _connections();
    final session = await _requireSession(config);
    final profile = await _hydrateProfile(config, session);
    final now = _nowMs();

    final createdRaw = await _insert(
      config,
      'character_art',
      {
        'character_name': characterName.trim(),
        'book_title': bookTitle.trim(),
        'book_author': bookAuthor.trim(),
        'description': description.trim(),
        'image_url': imageUrl.trim(),
        'submitter_id': session.userId,
        'submitter_username': profile.effectiveName,
        'ai_model': aiModel.trim(),
        'prompt': prompt.trim(),
        'tags': tags,
        'status': 'PENDING',
        'submitted_at': now,
      },
      accessToken: session.accessToken,
      returning: true,
    );
    final created = CharacterArtItem.fromSupabaseJson(createdRaw);
    if (created == null) {
      throw const CommunityBackendException(
        'Supabase did not return the created character_art record.',
      );
    }
    return created;
  }

  @override
  Future<bool> toggleCharacterArtLike(String artId) async {
    final config = await _connections();
    final session = await _requireSession(config);
    final existing = await _select(
      config,
      'character_art_likes',
      filters: {'art_id': artId, 'user_id': session.userId},
      columns: 'id',
      limit: 1,
      accessToken: session.accessToken,
    );
    if (existing.isNotEmpty) {
      await _delete(
        config,
        'character_art_likes',
        filters: {'art_id': artId, 'user_id': session.userId},
        accessToken: session.accessToken,
      );
      try {
        await _rpc(
          config,
          'decrement_art_likes',
          params: {'art_id': artId},
          accessToken: session.accessToken,
        );
      } catch (_) {}
      return false;
    } else {
      await _insert(
        config,
        'character_art_likes',
        {'art_id': artId, 'user_id': session.userId},
        accessToken: session.accessToken,
        returning: false,
      );
      try {
        await _rpc(
          config,
          'increment_art_likes',
          params: {'art_id': artId},
          accessToken: session.accessToken,
        );
      } catch (_) {}
      return true;
    }
  }

  // ---- Feature Store (Real IReader Official Plugin Repo) & Badges & Stones ----

  @override
  Future<List<FeaturePluginItem>> fetchOfficialPlugins() async {
    final config = await _connections();
    final url = config.pluginRepoUrl.trim().isEmpty
        ? SyncConfig.defaultPluginRepoUrl
        : config.pluginRepoUrl.trim();
    return _withClient((httpClient) async {
      final response = await httpClient
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw CommunityBackendException(
          'Failed to fetch plugin repository (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
      final decoded = jsonDecode(response.body);
      final rawList = decoded is Map ? decoded['plugins'] : decoded;
      if (rawList is! List) return const [];
      return [
        for (final entry in rawList) ?FeaturePluginItem.fromIndexJson(entry),
      ];
    });
  }

  @override
  Future<List<BadgeCatalogItem>> fetchAvailableBadges() async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final rows = await _select(
      config,
      'badges',
      filters: {'is_available': 'true'},
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [for (final row in rows) ?BadgeCatalogItem.fromSupabaseJson(row)];
  }

  @override
  Future<List<SpiritStoneTransaction>> fetchSpiritStoneTransactions({
    int limit = 50,
  }) async {
    final config = await _connections();
    final session = await _requireSession(config);
    final rows = await _select(
      config,
      'spirit_stone_transactions',
      filters: {'user_id': session.userId},
      orderBy: 'created_at',
      ascending: false,
      limit: limit,
      accessToken: session.accessToken,
    );
    return [
      for (final row in rows) ?SpiritStoneTransaction.fromSupabaseJson(row),
    ];
  }

  @override
  Future<DailyCheckinResult> claimDailyCheckIn() async {
    final config = await _connections();
    final session = await _requireSession(config);
    final res = await _rpc(
      config,
      'checkin_daily',
      accessToken: session.accessToken,
    );
    if (res is! Map) {
      throw const CommunityBackendException(
        'Unexpected response from checkin_daily RPC.',
      );
    }
    _profileCache = null;
    return DailyCheckinResult(
      alreadyClaimed: res['already'] == true,
      streakDay: res['streak_day'] is num
          ? (res['streak_day'] as num).toInt()
          : 0,
      reward: res['reward'] is num ? (res['reward'] as num).toInt() : 0,
    );
  }

  @override
  Future<int> spendSpiritStones({
    required String itemType,
    required String itemId,
    required int cost,
  }) async {
    final config = await _connections();
    final session = await _requireSession(config);
    final res = await _rpc(
      config,
      'spend_stones',
      params: {'p_item_type': itemType, 'p_item_id': itemId, 'p_cost': cost},
      accessToken: session.accessToken,
    );
    if (res is! Map) {
      throw const CommunityBackendException(
        'Unexpected response from spend_stones RPC.',
      );
    }
    if (res['ok'] != true) {
      throw CommunityBackendException(
        res['reason'] is String ? res['reason'] as String : 'SPEND_FAILED',
      );
    }
    _profileCache = null;
    return res['balance'] is num ? (res['balance'] as num).toInt() : 0;
  }

  @override
  Future<void> submitPaymentProof({
    required String badgeId,
    required String transactionId,
    required String paymentMethod,
    String proofImageUrl = '',
  }) async {
    if (badgeId.trim().isEmpty ||
        transactionId.trim().isEmpty ||
        paymentMethod.trim().isEmpty) {
      throw const CommunityBackendException(
        'Enter badge ID, payment method, and transaction ID.',
      );
    }
    final urlErr = CommunityValidators.validateHttpsUrl(
      proofImageUrl,
      requiredField: false,
    );
    if (urlErr != null) throw CommunityBackendException(urlErr);

    final config = await _connections();
    final session = await _requireSession(config);
    await _insert(
      config,
      'payment_proofs',
      {
        'user_id': session.userId,
        'badge_id': badgeId.trim(),
        'transaction_id': transactionId.trim(),
        'payment_method': paymentMethod.trim(),
        if (proofImageUrl.trim().isNotEmpty)
          'proof_image_url': proofImageUrl.trim(),
        'status': 'PENDING',
      },
      accessToken: session.accessToken,
      returning: false,
    );
  }

  // ---- Developer Portal ----

  @override
  Future<List<DeveloperPluginItem>> fetchDeveloperPlugins() async {
    final config = await _connections();
    final session = await _requireSession(config);
    final rows = await _select(
      config,
      'developer_plugins',
      filters: {'developer_id': session.userId},
      orderBy: 'created_at',
      ascending: false,
      accessToken: session.accessToken,
    );
    return [for (final row in rows) ?DeveloperPluginItem.fromSupabaseJson(row)];
  }

  @override
  Future<DeveloperPluginItem> registerDeveloperPlugin({
    required String pluginId,
    required String pluginName,
    required String pluginVersion,
    required String description,
    String monetizationType = 'FREE',
  }) async {
    final err = CommunityValidators.validatePluginSubmission(
      pluginId: pluginId,
      name: pluginName,
      version: pluginVersion,
    );
    if (err != null) throw CommunityBackendException(err);

    final config = await _connections();
    final session = await _requireSession(config);
    final profile = await _hydrateProfile(config, session);
    if (!profile.hasDeveloperAccess) {
      throw const CommunityBackendException(
        'Developer Portal requires a server-assigned developer badge or admin account.',
        statusCode: 403,
      );
    }

    final createdRaw = await _insert(
      config,
      'developer_plugins',
      {
        'developer_id': session.userId,
        'plugin_id': pluginId.trim(),
        'plugin_name': pluginName.trim(),
        'plugin_version': pluginVersion.trim(),
        'description': description.trim(),
        'monetization_type': monetizationType.trim().toUpperCase(),
        'is_published': false,
      },
      accessToken: session.accessToken,
      returning: true,
    );
    final created = DeveloperPluginItem.fromSupabaseJson(createdRaw);
    if (created == null) {
      throw const CommunityBackendException(
        'Supabase did not return the created developer_plugins row.',
      );
    }
    return created;
  }

  // ---- Admin Tools (strictly server-checked is_user_admin) ----

  Future<({SyncConnections config, SupabaseAuthSession session})>
  _requireAdmin() async {
    final config = await _connections();
    final session = await _requireSession(config);
    final profile = await _hydrateProfile(config, session);
    if (!profile.isAdmin) {
      throw const CommunityBackendException(
        'syncConfig.adminOnly',
        statusCode: 403,
      );
    }
    return (config: config, session: session);
  }

  @override
  Future<List<PaymentProofItem>> fetchPendingPaymentProofs() async {
    final admin = await _requireAdmin();
    final rows = await _select(
      admin.config,
      'payment_proofs',
      filters: {'status': 'PENDING'},
      orderBy: 'submitted_at',
      ascending: false,
      accessToken: admin.session.accessToken,
    );
    return [for (final row in rows) ?PaymentProofItem.fromSupabaseJson(row)];
  }

  @override
  Future<void> reviewPaymentProof({
    required String proofId,
    required ModerationStatus decision,
  }) async {
    final admin = await _requireAdmin();
    final updatedRaw = await _patch(
      admin.config,
      'payment_proofs',
      filters: {'id': proofId},
      payload: {
        'status': decision.apiValue,
        'reviewed_by': admin.session.userId,
        'reviewed_at': DateTime.now().toUtc().toIso8601String(),
      },
      accessToken: admin.session.accessToken,
      returning: true,
    );
    if (decision == ModerationStatus.approved) {
      final proof = PaymentProofItem.fromSupabaseJson(updatedRaw);
      if (proof != null &&
          proof.userId.isNotEmpty &&
          proof.badgeId.isNotEmpty) {
        await _rpc(
          admin.config,
          'grant_badge_to_user',
          params: {'p_user_id': proof.userId, 'p_badge_id': proof.badgeId},
          accessToken: admin.session.accessToken,
        );
      }
    }
  }

  @override
  Future<List<CharacterArtItem>> fetchPendingCharacterArt() async {
    final admin = await _requireAdmin();
    final rows = await _select(
      admin.config,
      'character_art',
      filters: {'status': 'PENDING'},
      orderBy: 'submitted_at',
      ascending: false,
      accessToken: admin.session.accessToken,
    );
    return [for (final row in rows) ?CharacterArtItem.fromSupabaseJson(row)];
  }

  @override
  Future<void> reviewCharacterArt({
    required String artId,
    required ModerationStatus decision,
    String rejectionReason = '',
  }) async {
    final admin = await _requireAdmin();
    await _patch(
      admin.config,
      'character_art',
      filters: {'id': artId},
      payload: {
        'status': decision.apiValue,
        if (rejectionReason.trim().isNotEmpty)
          'rejection_reason': rejectionReason.trim(),
      },
      accessToken: admin.session.accessToken,
      returning: false,
    );
  }

  @override
  Future<List<AdminUserItem>> fetchAdminUsers({
    String? search,
    int limit = 50,
  }) async {
    final admin = await _requireAdmin();
    final res = await _rpc(
      admin.config,
      'admin_get_all_users',
      params: {
        'p_limit': limit,
        'p_offset': 0,
        if (search != null && search.trim().isNotEmpty)
          'p_search': search.trim(),
      },
      accessToken: admin.session.accessToken,
    );
    if (res is! List) return const [];
    return [for (final row in res) ?AdminUserItem.fromSupabaseJson(row)];
  }

  @override
  Future<void> adminAssignBadge({
    required String userId,
    required String badgeId,
  }) async {
    final admin = await _requireAdmin();
    await _rpc(
      admin.config,
      'admin_assign_badge_to_user',
      params: {'p_user_id': userId, 'p_badge_id': badgeId},
      accessToken: admin.session.accessToken,
    );
  }

  @override
  Future<void> postAnnouncement({
    required String title,
    required String body,
    String discordUrl = '',
  }) async {
    if (title.trim().isEmpty && body.trim().isEmpty) {
      throw const CommunityBackendException(
        'Enter an announcement title or body.',
      );
    }
    final admin = await _requireAdmin();
    await _insert(
      admin.config,
      'community_announcements',
      {
        'title': title.trim(),
        'body': body.trim(),
        'author_id': admin.session.userId,
        if (discordUrl.trim().isNotEmpty)
          'discord_message_url': discordUrl.trim(),
      },
      accessToken: admin.session.accessToken,
      returning: false,
    );
  }

  // ---- Book & Chapter Reviews ----

  static String _normalizeBookTitle(String title) => title.trim().toLowerCase();

  @override
  Future<List<RemoteBookReviewItem>> fetchBookReviews(String bookTitle) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final normalized = _normalizeBookTitle(bookTitle);
    if (normalized.isEmpty) return const [];
    final rows = await _select(
      config,
      'book_reviews',
      filters: {'book_title': normalized},
      columns: '*,users(username)',
      orderBy: 'created_at',
      ascending: false,
      limit: 50,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [
      for (final row in rows) ?RemoteBookReviewItem.fromSupabaseJson(row),
    ];
  }

  @override
  Future<RemoteBookReviewItem> submitBookReview({
    required String bookTitle,
    required int rating,
    required String reviewText,
  }) async {
    final normalized = _normalizeBookTitle(bookTitle);
    final text = reviewText.trim();
    if (normalized.isEmpty || text.isEmpty) {
      throw const CommunityBackendException(
        'Enter both a book title and review text.',
      );
    }
    if (rating < 1 || rating > 5) {
      throw const CommunityBackendException('Rating must be between 1 and 5.');
    }
    final config = await _connections();
    final session = await _requireSession(config);
    final created = await _insert(
      config,
      'book_reviews',
      {
        'user_id': session.userId,
        'book_title': normalized,
        'rating': rating,
        'review_text': text,
      },
      accessToken: session.accessToken,
      returning: true,
    );
    final parsed = RemoteBookReviewItem.fromSupabaseJson(created);
    if (parsed == null) {
      throw const CommunityBackendException(
        'Supabase did not return the created book_reviews row.',
      );
    }
    return parsed;
  }

  @override
  Future<List<RemoteChapterReviewItem>> fetchChapterReviews(
    String bookTitle,
  ) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final normalized = _normalizeBookTitle(bookTitle);
    if (normalized.isEmpty) return const [];
    final rows = await _select(
      config,
      'chapter_reviews',
      filters: {'book_title': normalized},
      columns: '*,users(username)',
      orderBy: 'created_at',
      ascending: false,
      limit: 50,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [
      for (final row in rows) ?RemoteChapterReviewItem.fromSupabaseJson(row),
    ];
  }

  @override
  Future<RemoteChapterReviewItem> submitChapterReview({
    required String bookTitle,
    required String chapterName,
    required int rating,
    required String reviewText,
  }) async {
    final normalized = _normalizeBookTitle(bookTitle);
    final chap = chapterName.trim();
    final text = reviewText.trim();
    if (normalized.isEmpty || chap.isEmpty || text.isEmpty) {
      throw const CommunityBackendException(
        'Enter book title, chapter name, and review text.',
      );
    }
    if (rating < 1 || rating > 5) {
      throw const CommunityBackendException('Rating must be between 1 and 5.');
    }
    final config = await _connections();
    final session = await _requireSession(config);
    final created = await _insert(
      config,
      'chapter_reviews',
      {
        'user_id': session.userId,
        'book_title': normalized,
        'chapter_name': chap,
        'rating': rating,
        'review_text': text,
      },
      accessToken: session.accessToken,
      returning: true,
    );
    final parsed = RemoteChapterReviewItem.fromSupabaseJson(created);
    if (parsed == null) {
      throw const CommunityBackendException(
        'Supabase did not return the created chapter_reviews row.',
      );
    }
    return parsed;
  }

  // ---- Global & Community Glossaries ----

  @override
  Future<List<RemoteGlossaryEntry>> fetchCommunityGlossaries({
    String? bookKey,
  }) async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final filters = <String, String>{};
    if (bookKey != null && bookKey.trim().isNotEmpty) {
      filters['book_key'] = bookKey.trim();
    }
    final rows = await _select(
      config,
      'community_glossaries',
      filters: filters,
      orderBy: 'upvotes',
      ascending: false,
      limit: 100,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    return [for (final row in rows) ?RemoteGlossaryEntry.fromSupabaseJson(row)];
  }

  @override
  Future<List<RemoteGlossaryEntry>> fetchMyGlossaries() async {
    final config = await _connections();
    final session = await _requireSession(config);
    final rows = await _select(
      config,
      'glossary_entries',
      filters: {'user_id': session.userId},
      orderBy: 'updated_at',
      ascending: false,
      limit: 200,
      accessToken: session.accessToken,
    );
    return [for (final row in rows) ?RemoteGlossaryEntry.fromSupabaseJson(row)];
  }

  @override
  Future<void> syncGlossaryEntry({
    required String bookKey,
    required String bookTitle,
    required String sourceTerm,
    required String targetTerm,
    String termType = 'custom',
    String notes = '',
    bool isPublic = false,
  }) async {
    if (sourceTerm.trim().isEmpty || targetTerm.trim().isEmpty) {
      throw const CommunityBackendException(
        'Glossary source and target terms cannot be empty.',
      );
    }
    final config = await _connections();
    final session = await _requireSession(config);
    await _insert(
      config,
      'glossary_entries',
      {
        'user_id': session.userId,
        'book_key': bookKey.trim().isEmpty ? 'global' : bookKey.trim(),
        'book_title': bookTitle.trim().isEmpty ? 'Global' : bookTitle.trim(),
        'source_term': sourceTerm.trim(),
        'target_term': targetTerm.trim(),
        'term_type': termType.trim().isEmpty ? 'custom' : termType.trim(),
        if (notes.trim().isNotEmpty) 'notes': notes.trim(),
        'is_public': isPublic,
      },
      accessToken: session.accessToken,
      onConflict: 'user_id,book_key,source_term',
      returning: false,
    );
  }

  // ---- Achievements ----

  @override
  Future<List<RemoteAchievementItem>> fetchAchievements() async {
    final config = await _connections();
    final session = await _ensureFreshSession(config);
    final defs = await _select(
      config,
      'achievement_definitions',
      filters: {'is_active': 'true'},
      orderBy: 'sort_order',
      ascending: true,
      limit: 100,
      publicRead: true,
      accessToken: session?.accessToken,
    );
    final progressById = <String, Map<String, Object?>>{};
    if (session != null) {
      try {
        final userRows = await _select(
          config,
          'user_achievements',
          filters: {'user_id': session.userId},
          accessToken: session.accessToken,
        );
        for (final row in userRows) {
          if (row is Map && row['achievement_id'] is String) {
            progressById[row['achievement_id'] as String] =
                Map<String, Object?>.from(row);
          }
        }
      } catch (_) {}
    }
    return [
      for (final def in defs)
        if (def is Map && def['id'] is String)
          ?RemoteAchievementItem.fromSupabaseJson(
            def,
            progress: progressById[def['id']]?['progress'] is num
                ? (progressById[def['id']]!['progress'] as num).toInt()
                : 0,
            isCompleted: progressById[def['id']]?['is_completed'] == true,
            earnedAt: progressById[def['id']]?['earned_at'] is String
                ? progressById[def['id']]!['earned_at'] as String
                : '',
          ),
    ];
  }

  @override
  Future<List<RemoteAchievementItem>> evaluateAchievements() async {
    final config = await _connections();
    final session = await _requireSession(config);
    final res = await _rpc(
      config,
      'evaluate_achievements',
      params: {'p_user': session.userId},
      accessToken: session.accessToken,
    );
    _profileCache = null;
    if (res is! List) return const [];
    return [
      for (final row in res)
        ?RemoteAchievementItem.fromSupabaseJson(row, isCompleted: true),
    ];
  }

  @override
  void invalidateCache() {
    _profileCache = null;
  }
}
