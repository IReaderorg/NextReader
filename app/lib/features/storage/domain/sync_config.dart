/// Local Sync, Supabase Cloud Backup (IReader 1-project or 7-project schema),
/// Official Plugin Repository, and WiFi Sync configuration persisted on-device.
/// No secrets or private Supabase keys are hardcoded in source.
final class SyncConfig {
  const SyncConfig({
    this.supabaseUrl = '',
    this.supabaseAnonKey = '',
    this.authUrl = '',
    this.authKey = '',
    this.readingUrl = '',
    this.readingKey = '',
    this.libraryUrl = '',
    this.libraryKey = '',
    this.bookReviewsUrl = '',
    this.bookReviewsKey = '',
    this.chapterReviewsUrl = '',
    this.chapterReviewsKey = '',
    this.badgesUrl = '',
    this.badgesKey = '',
    this.analyticsUrl = '',
    this.analyticsKey = '',
    this.communityProxyUrl = defaultCommunityProxyUrl,
    this.pluginRepoUrl = defaultPluginRepoUrl,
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

  /// Official public IReader Cloudflare Worker proxy (no client secrets).
  static const defaultCommunityProxyUrl =
      'https://ireader-community-proxy.ireaderorg.workers.dev';

  /// Official public IReader Discord guild widget endpoint.
  static const defaultDiscordWidgetUrl =
      'https://discord.com/api/guilds/924642990314627143/widget.json';

  /// Official IReader supporter donation page.
  static const defaultDonationUrl = 'https://kazemcodes.netlify.app';

  final String supabaseUrl;
  final String supabaseAnonKey;
  final String authUrl;
  final String authKey;
  final String readingUrl;
  final String readingKey;
  final String libraryUrl;
  final String libraryKey;
  final String bookReviewsUrl;
  final String bookReviewsKey;
  final String chapterReviewsUrl;
  final String chapterReviewsKey;
  final String badgesUrl;
  final String badgesKey;
  final String analyticsUrl;
  final String analyticsKey;
  final String communityProxyUrl;
  final String pluginRepoUrl;
  final bool autoBackupEnabled;
  final int backupIntervalHours;
  final int maxLocalBackups;
  final bool includeCovers;
  final bool wifiSyncEnabled;
  final int wifiSyncPort;

  static String _pick(String specific, String fallback) {
    final s = specific.trim();
    return s.isNotEmpty ? s : fallback.trim();
  }

  /// Resolves the effective (url, anonKey) pair for each IReader logical
  /// Supabase project, falling back to the unified single-project credentials.
  ({String url, String anonKey}) get effectiveAuth => (
    url: _pick(authUrl, supabaseUrl),
    anonKey: _pick(authKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveReading => (
    url: _pick(readingUrl, supabaseUrl),
    anonKey: _pick(readingKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveLibrary => (
    url: _pick(libraryUrl, supabaseUrl),
    anonKey: _pick(libraryKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveBookReviews => (
    url: _pick(bookReviewsUrl, supabaseUrl),
    anonKey: _pick(bookReviewsKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveChapterReviews => (
    url: _pick(chapterReviewsUrl, supabaseUrl),
    anonKey: _pick(chapterReviewsKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveBadges => (
    url: _pick(badgesUrl, supabaseUrl),
    anonKey: _pick(badgesKey, supabaseAnonKey),
  );

  ({String url, String anonKey}) get effectiveAnalytics => (
    url: _pick(analyticsUrl, _pick(authUrl, supabaseUrl)),
    anonKey: _pick(analyticsKey, _pick(authKey, supabaseAnonKey)),
  );

  bool get hasSupabase {
    final auth = effectiveAuth;
    return auth.url.isNotEmpty && auth.anonKey.isNotEmpty;
  }

  bool get hasMultiProjectOverrides =>
      authUrl.trim().isNotEmpty ||
      readingUrl.trim().isNotEmpty ||
      libraryUrl.trim().isNotEmpty ||
      bookReviewsUrl.trim().isNotEmpty ||
      chapterReviewsUrl.trim().isNotEmpty ||
      badgesUrl.trim().isNotEmpty ||
      analyticsUrl.trim().isNotEmpty;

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

  /// Parses an IReader-compatible Supabase config snippet:
  /// - JSON: `{"url":"https://...supabase.co","key":"eyJ..."}`
  /// - `local.properties` / `config.properties` key=value lines
  ///   (`supabase.auth.url=...`, `supabase.auth.key=...`, `supabase.url=...`, etc.)
  /// - Raw two-line URL + anon key paste.
  SyncConfig? importIReaderConfig(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    String singleUrl = supabaseUrl;
    String singleKey = supabaseAnonKey;
    String nextAuthUrl = authUrl;
    String nextAuthKey = authKey;
    String nextReadingUrl = readingUrl;
    String nextReadingKey = readingKey;
    String nextLibraryUrl = libraryUrl;
    String nextLibraryKey = libraryKey;
    String nextBookRevUrl = bookReviewsUrl;
    String nextBookRevKey = bookReviewsKey;
    String nextChapRevUrl = chapterReviewsUrl;
    String nextChapRevKey = chapterReviewsKey;
    String nextBadgesUrl = badgesUrl;
    String nextBadgesKey = badgesKey;
    String nextAnalyticsUrl = analyticsUrl;
    String nextAnalyticsKey = analyticsKey;
    String nextProxyUrl = communityProxyUrl;
    var matchedAny = false;

    final jsonUrl = RegExp(r'"url"\s*:\s*"([^"]+)"').firstMatch(trimmed);
    final jsonKey =
        RegExp(r'"key"\s*:\s*"([^"]+)"').firstMatch(trimmed) ??
        RegExp(r'"anonKey"\s*:\s*"([^"]+)"').firstMatch(trimmed);
    if (jsonUrl != null && jsonKey != null) {
      singleUrl = jsonUrl.group(1)!.trim();
      singleKey = jsonKey.group(1)!.trim();
      matchedAny = true;
    } else {
      for (final rawLine in trimmed.split(RegExp(r'\r?\n'))) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        final eq = line.indexOf('=');
        if (eq > 0) {
          final k = line.substring(0, eq).trim().toLowerCase();
          final v = line.substring(eq + 1).trim();
          if (v.isEmpty) continue;
          switch (k) {
            case 'supabase.url':
            case 'supabase_url':
            case 'single_project_url':
            case 'user_supabase_url':
              singleUrl = v;
              matchedAny = true;
            case 'supabase.key':
            case 'supabase.anon.key':
            case 'supabase_key':
            case 'supabase_anon_key':
            case 'single_project_key':
            case 'user_supabase_anon_key':
              singleKey = v;
              matchedAny = true;
            case 'supabase.auth.url':
            case 'supabase_auth_url':
              nextAuthUrl = v;
              if (singleUrl.isEmpty) singleUrl = v;
              matchedAny = true;
            case 'supabase.auth.key':
            case 'supabase_auth_key':
              nextAuthKey = v;
              if (singleKey.isEmpty) singleKey = v;
              matchedAny = true;
            case 'supabase.reading.url':
            case 'supabase_reading_url':
              nextReadingUrl = v;
              matchedAny = true;
            case 'supabase.reading.key':
            case 'supabase_reading_key':
              nextReadingKey = v;
              matchedAny = true;
            case 'supabase.library.url':
            case 'supabase_library_url':
              nextLibraryUrl = v;
              matchedAny = true;
            case 'supabase.library.key':
            case 'supabase_library_key':
              nextLibraryKey = v;
              matchedAny = true;
            case 'supabase.book_reviews.url':
            case 'supabase_book_reviews_url':
              nextBookRevUrl = v;
              matchedAny = true;
            case 'supabase.book_reviews.key':
            case 'supabase_book_reviews_key':
              nextBookRevKey = v;
              matchedAny = true;
            case 'supabase.chapter_reviews.url':
            case 'supabase_chapter_reviews_url':
              nextChapRevUrl = v;
              matchedAny = true;
            case 'supabase.chapter_reviews.key':
            case 'supabase_chapter_reviews_key':
              nextChapRevKey = v;
              matchedAny = true;
            case 'supabase.badges.url':
            case 'supabase_badges_url':
              nextBadgesUrl = v;
              matchedAny = true;
            case 'supabase.badges.key':
            case 'supabase_badges_key':
              nextBadgesKey = v;
              matchedAny = true;
            case 'supabase.analytics.url':
            case 'supabase_analytics_url':
            case 'supabase.community.url':
            case 'supabase_community_url':
              nextAnalyticsUrl = v;
              matchedAny = true;
            case 'supabase.analytics.key':
            case 'supabase_analytics_key':
            case 'supabase.community.key':
            case 'supabase_community_key':
              nextAnalyticsKey = v;
              matchedAny = true;
            case 'community.proxy.url':
            case 'community_proxy_url':
              nextProxyUrl = v;
              matchedAny = true;
          }
        } else if (line.startsWith('https://') || line.startsWith('http://')) {
          singleUrl = line;
          matchedAny = true;
        } else if ((line.startsWith('ey') || line.startsWith('sb_')) &&
            line.length > 24) {
          singleKey = line;
          matchedAny = true;
        }
      }
    }

    if (!matchedAny) return null;
    final candidate = copyWith(
      supabaseUrl: singleUrl,
      supabaseAnonKey: singleKey,
      authUrl: nextAuthUrl,
      authKey: nextAuthKey,
      readingUrl: nextReadingUrl,
      readingKey: nextReadingKey,
      libraryUrl: nextLibraryUrl,
      libraryKey: nextLibraryKey,
      bookReviewsUrl: nextBookRevUrl,
      bookReviewsKey: nextBookRevKey,
      chapterReviewsUrl: nextChapRevUrl,
      chapterReviewsKey: nextChapRevKey,
      badgesUrl: nextBadgesUrl,
      badgesKey: nextBadgesKey,
      analyticsUrl: nextAnalyticsUrl,
      analyticsKey: nextAnalyticsKey,
      communityProxyUrl: nextProxyUrl,
    );
    if (!candidate.hasSupabase) return null;
    if (validateSupabaseUrl(candidate.effectiveAuth.url) != null) return null;
    return candidate;
  }

  /// Exports a portable IReader-compatible JSON string for sharing across devices.
  String exportIReaderJson() {
    final auth = effectiveAuth;
    final escapedUrl = auth.url.replaceAll('"', r'\"');
    final escapedKey = auth.anonKey.replaceAll('"', r'\"');
    return '{"url":"$escapedUrl","key":"$escapedKey","version":1}';
  }

  SyncConfig copyWith({
    String? supabaseUrl,
    String? supabaseAnonKey,
    String? authUrl,
    String? authKey,
    String? readingUrl,
    String? readingKey,
    String? libraryUrl,
    String? libraryKey,
    String? bookReviewsUrl,
    String? bookReviewsKey,
    String? chapterReviewsUrl,
    String? chapterReviewsKey,
    String? badgesUrl,
    String? badgesKey,
    String? analyticsUrl,
    String? analyticsKey,
    String? communityProxyUrl,
    String? pluginRepoUrl,
    bool? autoBackupEnabled,
    int? backupIntervalHours,
    int? maxLocalBackups,
    bool? includeCovers,
    bool? wifiSyncEnabled,
    int? wifiSyncPort,
  }) => SyncConfig(
    supabaseUrl: supabaseUrl ?? this.supabaseUrl,
    supabaseAnonKey: supabaseAnonKey ?? this.supabaseAnonKey,
    authUrl: authUrl ?? this.authUrl,
    authKey: authKey ?? this.authKey,
    readingUrl: readingUrl ?? this.readingUrl,
    readingKey: readingKey ?? this.readingKey,
    libraryUrl: libraryUrl ?? this.libraryUrl,
    libraryKey: libraryKey ?? this.libraryKey,
    bookReviewsUrl: bookReviewsUrl ?? this.bookReviewsUrl,
    bookReviewsKey: bookReviewsKey ?? this.bookReviewsKey,
    chapterReviewsUrl: chapterReviewsUrl ?? this.chapterReviewsUrl,
    chapterReviewsKey: chapterReviewsKey ?? this.chapterReviewsKey,
    badgesUrl: badgesUrl ?? this.badgesUrl,
    badgesKey: badgesKey ?? this.badgesKey,
    analyticsUrl: analyticsUrl ?? this.analyticsUrl,
    analyticsKey: analyticsKey ?? this.analyticsKey,
    communityProxyUrl: communityProxyUrl ?? this.communityProxyUrl,
    pluginRepoUrl: pluginRepoUrl ?? this.pluginRepoUrl,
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
    'authUrl': authUrl,
    'authKey': authKey,
    'readingUrl': readingUrl,
    'readingKey': readingKey,
    'libraryUrl': libraryUrl,
    'libraryKey': libraryKey,
    'bookReviewsUrl': bookReviewsUrl,
    'bookReviewsKey': bookReviewsKey,
    'chapterReviewsUrl': chapterReviewsUrl,
    'chapterReviewsKey': chapterReviewsKey,
    'badgesUrl': badgesUrl,
    'badgesKey': badgesKey,
    'analyticsUrl': analyticsUrl,
    'analyticsKey': analyticsKey,
    'communityProxyUrl': communityProxyUrl,
    'pluginRepoUrl': pluginRepoUrl,
    'autoBackupEnabled': autoBackupEnabled,
    'backupIntervalHours': backupIntervalHours,
    'maxLocalBackups': maxLocalBackups,
    'includeCovers': includeCovers,
    'wifiSyncEnabled': wifiSyncEnabled,
    'wifiSyncPort': wifiSyncPort,
  };

  static String _str(Object? v, [String fallback = '']) =>
      v is String ? v : fallback;

  static SyncConfig fromJson(Object? raw) {
    if (raw is! Map) return const SyncConfig();
    final interval = raw['backupIntervalHours'];
    final maxBackups = raw['maxLocalBackups'];
    final port = raw['wifiSyncPort'];
    final repo = _str(raw['pluginRepoUrl']).trim();
    final proxy = _str(raw['communityProxyUrl']).trim();
    return SyncConfig(
      supabaseUrl: _str(raw['supabaseUrl']),
      supabaseAnonKey: _str(raw['supabaseAnonKey']),
      authUrl: _str(raw['authUrl']),
      authKey: _str(raw['authKey']),
      readingUrl: _str(raw['readingUrl']),
      readingKey: _str(raw['readingKey']),
      libraryUrl: _str(raw['libraryUrl']),
      libraryKey: _str(raw['libraryKey']),
      bookReviewsUrl: _str(raw['bookReviewsUrl']),
      bookReviewsKey: _str(raw['bookReviewsKey']),
      chapterReviewsUrl: _str(raw['chapterReviewsUrl']),
      chapterReviewsKey: _str(raw['chapterReviewsKey']),
      badgesUrl: _str(raw['badgesUrl']),
      badgesKey: _str(raw['badgesKey']),
      analyticsUrl: _str(raw['analyticsUrl']),
      analyticsKey: _str(raw['analyticsKey']),
      communityProxyUrl: proxy.isEmpty ? defaultCommunityProxyUrl : proxy,
      pluginRepoUrl: repo.isEmpty ? defaultPluginRepoUrl : repo,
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
