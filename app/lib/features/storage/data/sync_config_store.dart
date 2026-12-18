import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/sync_config.dart';

/// Persists Sync & Cloud Backup settings under `syncConfig.v1` in
/// SharedPreferences (backed by `preferences.json` on nextreader-server),
/// falling back to build-time `--dart-define=SUPABASE_*` values if present
/// (matching IReader's `BuildConfig` / `PlatformConfig` precedence).
final class SharedPreferencesSyncConfigStore implements SyncConfigStore {
  SharedPreferencesSyncConfigStore([this._preferences]);

  static const _key = 'syncConfig.v1';

  // Optional build-time defaults (empty unless passed via --dart-define).
  static const _envUrl = String.fromEnvironment('SUPABASE_URL');
  static const _envAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const _envAuthUrl = String.fromEnvironment('SUPABASE_AUTH_URL');
  static const _envAuthKey = String.fromEnvironment('SUPABASE_AUTH_KEY');
  static const _envReadingUrl = String.fromEnvironment('SUPABASE_READING_URL');
  static const _envReadingKey = String.fromEnvironment('SUPABASE_READING_KEY');
  static const _envLibraryUrl = String.fromEnvironment('SUPABASE_LIBRARY_URL');
  static const _envLibraryKey = String.fromEnvironment('SUPABASE_LIBRARY_KEY');
  static const _envBookRevUrl = String.fromEnvironment(
    'SUPABASE_BOOK_REVIEWS_URL',
  );
  static const _envBookRevKey = String.fromEnvironment(
    'SUPABASE_BOOK_REVIEWS_KEY',
  );
  static const _envChapRevUrl = String.fromEnvironment(
    'SUPABASE_CHAPTER_REVIEWS_URL',
  );
  static const _envChapRevKey = String.fromEnvironment(
    'SUPABASE_CHAPTER_REVIEWS_KEY',
  );
  static const _envBadgesUrl = String.fromEnvironment('SUPABASE_BADGES_URL');
  static const _envBadgesKey = String.fromEnvironment('SUPABASE_BADGES_KEY');
  static const _envAnalyticsUrl = String.fromEnvironment(
    'SUPABASE_ANALYTICS_URL',
  );
  static const _envAnalyticsKey = String.fromEnvironment(
    'SUPABASE_ANALYTICS_KEY',
  );
  static const _envProxyUrl = String.fromEnvironment('COMMUNITY_PROXY_URL');

  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  static SyncConfig _envDefaults() => SyncConfig(
    supabaseUrl: _envUrl.isNotEmpty ? _envUrl : _envAuthUrl,
    supabaseAnonKey: _envAnonKey.isNotEmpty ? _envAnonKey : _envAuthKey,
    authUrl: _envAuthUrl,
    authKey: _envAuthKey,
    readingUrl: _envReadingUrl,
    readingKey: _envReadingKey,
    libraryUrl: _envLibraryUrl,
    libraryKey: _envLibraryKey,
    bookReviewsUrl: _envBookRevUrl,
    bookReviewsKey: _envBookRevKey,
    chapterReviewsUrl: _envChapRevUrl,
    chapterReviewsKey: _envChapRevKey,
    badgesUrl: _envBadgesUrl,
    badgesKey: _envBadgesKey,
    analyticsUrl: _envAnalyticsUrl,
    analyticsKey: _envAnalyticsKey,
    communityProxyUrl: _envProxyUrl.isNotEmpty
        ? _envProxyUrl
        : SyncConfig.defaultCommunityProxyUrl,
  );

  static String _merge(String saved, String env) =>
      saved.trim().isNotEmpty ? saved : env;

  @override
  Future<SyncConfig> load() async {
    final defaults = _envDefaults();
    try {
      final prefs = await _store();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return defaults;
      final saved = SyncConfig.fromJson(jsonDecode(raw));
      return saved.copyWith(
        supabaseUrl: _merge(saved.supabaseUrl, defaults.supabaseUrl),
        supabaseAnonKey: _merge(
          saved.supabaseAnonKey,
          defaults.supabaseAnonKey,
        ),
        authUrl: _merge(saved.authUrl, defaults.authUrl),
        authKey: _merge(saved.authKey, defaults.authKey),
        readingUrl: _merge(saved.readingUrl, defaults.readingUrl),
        readingKey: _merge(saved.readingKey, defaults.readingKey),
        libraryUrl: _merge(saved.libraryUrl, defaults.libraryUrl),
        libraryKey: _merge(saved.libraryKey, defaults.libraryKey),
        bookReviewsUrl: _merge(saved.bookReviewsUrl, defaults.bookReviewsUrl),
        bookReviewsKey: _merge(saved.bookReviewsKey, defaults.bookReviewsKey),
        chapterReviewsUrl: _merge(
          saved.chapterReviewsUrl,
          defaults.chapterReviewsUrl,
        ),
        chapterReviewsKey: _merge(
          saved.chapterReviewsKey,
          defaults.chapterReviewsKey,
        ),
        badgesUrl: _merge(saved.badgesUrl, defaults.badgesUrl),
        badgesKey: _merge(saved.badgesKey, defaults.badgesKey),
        analyticsUrl: _merge(saved.analyticsUrl, defaults.analyticsUrl),
        analyticsKey: _merge(saved.analyticsKey, defaults.analyticsKey),
      );
    } catch (_) {
      return defaults;
    }
  }

  @override
  Future<void> save(SyncConfig config) async {
    final prefs = await _store();
    await prefs.setString(_key, jsonEncode(config.toJson()));
  }
}
