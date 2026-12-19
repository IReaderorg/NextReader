// Pure-Dart domain models matching IReader's real Supabase SQL schema,
// official GitHub plugin repository index, and public Discord guild widget.
//
// Zero demo/placeholder rows or hardcoded secrets exist here.

enum ModerationStatus {
  pending,
  approved,
  rejected;

  String get label => switch (this) {
    ModerationStatus.pending => 'Pending review',
    ModerationStatus.approved => 'Approved',
    ModerationStatus.rejected => 'Rejected',
  };

  String get apiValue => switch (this) {
    ModerationStatus.pending => 'PENDING',
    ModerationStatus.approved => 'APPROVED',
    ModerationStatus.rejected => 'REJECTED',
  };

  static ModerationStatus parse(Object? raw) {
    if (raw is String) {
      switch (raw.trim().toUpperCase()) {
        case 'APPROVED':
          return ModerationStatus.approved;
        case 'REJECTED':
          return ModerationStatus.rejected;
        case 'PENDING':
          return ModerationStatus.pending;
      }
    }
    return ModerationStatus.pending;
  }
}

enum LeaderboardKind {
  reading,
  donations;

  String get label => switch (this) {
    LeaderboardKind.reading => 'Reading',
    LeaderboardKind.donations => 'Donations',
  };
}

final class SupabaseAuthSession {
  const SupabaseAuthSession({
    this.projectUrl = '',
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.email,
    required this.expiresAtMs,
  });

  final String projectUrl;
  final String accessToken;
  final String refreshToken;
  final String userId;
  final String email;
  final int expiresAtMs;

  bool isExpiredAt(int nowMs) =>
      expiresAtMs > 0 && nowMs >= expiresAtMs - 30000;

  Map<String, Object?> toJson() => {
    'projectUrl': projectUrl,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'userId': userId,
    'email': email,
    'expiresAtMs': expiresAtMs,
  };

  static SupabaseAuthSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final token = raw['accessToken'];
    final uid = raw['userId'];
    if (token is! String || token.isEmpty || uid is! String || uid.isEmpty) {
      return null;
    }
    return SupabaseAuthSession(
      projectUrl: raw['projectUrl'] is String
          ? raw['projectUrl'] as String
          : '',
      accessToken: token,
      refreshToken: raw['refreshToken'] is String
          ? raw['refreshToken'] as String
          : '',
      userId: uid,
      email: raw['email'] is String ? raw['email'] as String : '',
      expiresAtMs: raw['expiresAtMs'] is int ? raw['expiresAtMs'] as int : 0,
    );
  }
}

final class UserBadgeItem {
  const UserBadgeItem({
    required this.badgeId,
    required this.name,
    required this.description,
    required this.icon,
    required this.category,
    required this.rarity,
    this.imageUrl = '',
    this.type = 'ACHIEVEMENT',
    this.earnedAt = '',
    this.isPrimary = false,
    this.isFeatured = false,
  });

  final String badgeId;
  final String name;
  final String description;
  final String icon;
  final String category;
  final String rarity;
  final String imageUrl;
  final String type;
  final String earnedAt;
  final bool isPrimary;
  final bool isFeatured;

  static UserBadgeItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final nested = raw['badges'];
    if (nested is Map) {
      final id = _str(nested['id']);
      if (id.isEmpty) return null;
      return UserBadgeItem(
        badgeId: id,
        name: _str(nested['name'], id),
        description: _str(nested['description']),
        icon: _str(nested['icon']),
        category: _str(nested['category'], 'general'),
        rarity: _str(nested['rarity'], 'common'),
        imageUrl: _str(nested['image_url']),
        type: _str(nested['type'], 'ACHIEVEMENT'),
        earnedAt: _str(raw['earned_at']),
        isPrimary: raw['is_primary'] == true,
        isFeatured: raw['is_featured'] == true,
      );
    }
    final id = _str(raw['badge_id'], _str(raw['id']));
    if (id.isEmpty) return null;
    return UserBadgeItem(
      badgeId: id,
      name: _str(raw['badge_name'], _str(raw['name'], id)),
      description: _str(raw['badge_description'], _str(raw['description'])),
      icon: _str(raw['badge_icon'], _str(raw['icon'])),
      category: _str(raw['badge_category'], _str(raw['category'], 'general')),
      rarity: _str(raw['badge_rarity'], _str(raw['rarity'], 'common')),
      imageUrl: _str(raw['badge_image_url'], _str(raw['image_url'])),
      type: _str(raw['badge_type'], _str(raw['type'], 'ACHIEVEMENT')),
      earnedAt: _str(raw['earned_at']),
      isPrimary: raw['is_primary'] == true,
      isFeatured: raw['is_featured'] == true,
    );
  }
}

final class BadgeCatalogItem {
  const BadgeCatalogItem({
    required this.id,
    required this.name,
    required this.description,
    required this.icon,
    required this.category,
    required this.rarity,
    required this.type,
    this.imageUrl = '',
    this.price,
    this.costSpiritStones,
    this.isAvailable = true,
  });

  final String id;
  final String name;
  final String description;
  final String icon;
  final String category;
  final String rarity;
  final String type;
  final String imageUrl;
  final double? price;
  final int? costSpiritStones;
  final bool isAvailable;

  bool get isCosmetic =>
      type.toUpperCase() == 'COSMETIC' || (costSpiritStones ?? 0) > 0;

  static BadgeCatalogItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final name = _str(raw['name']);
    if (id.isEmpty || name.isEmpty) return null;
    final rawPrice = raw['price'];
    final rawStones = raw['cost_spirit_stones'];
    return BadgeCatalogItem(
      id: id,
      name: name,
      description: _str(raw['description']),
      icon: _str(raw['icon']),
      category: _str(raw['category'], 'general'),
      rarity: _str(raw['rarity'], 'common'),
      type: _str(raw['type'], 'ACHIEVEMENT'),
      imageUrl: _str(raw['image_url']),
      price: rawPrice is num ? rawPrice.toDouble() : null,
      costSpiritStones: rawStones is num ? rawStones.toInt() : null,
      isAvailable: raw['is_available'] != false,
    );
  }
}

/// Real authenticated user profile hydrated from Supabase `public.users` +
/// `public.user_badges` + `is_user_admin` RPC.
final class CloudProfile {
  const CloudProfile({
    required this.id,
    required this.email,
    required this.username,
    this.displayName = '',
    this.bio = '',
    this.avatarUrl = '',
    this.coverUrl = '',
    this.ethWalletAddress = '',
    this.level = 1,
    this.xp = 0,
    this.levelTitle = 'Novice Reader',
    this.spiritStones = 0,
    this.checkinStreak = 0,
    this.lastCheckinDate = '',
    this.isSupporter = false,
    this.isAdmin = false,
    this.badges = const [],
    this.createdAt = '',
  });

  final String id;
  final String email;
  final String username;
  final String displayName;
  final String bio;
  final String avatarUrl;
  final String coverUrl;
  final String ethWalletAddress;
  final int level;
  final int xp;
  final String levelTitle;
  final int spiritStones;
  final int checkinStreak;
  final String lastCheckinDate;
  final bool isSupporter;
  final bool isAdmin;
  final List<UserBadgeItem> badges;
  final String createdAt;

  String get effectiveName {
    if (displayName.trim().isNotEmpty) return displayName.trim();
    if (username.trim().isNotEmpty) return username.trim();
    if (email.trim().isNotEmpty) return email.split('@').first;
    return 'Reader';
  }

  /// Developer access requires either an admin account or a server-granted
  /// developer/contributor badge on Supabase.
  bool get hasDeveloperAccess =>
      isAdmin ||
      badges.any(
        (b) =>
            b.badgeId.toLowerCase().contains('dev') ||
            b.category.toLowerCase() == 'contributor',
      );

  bool ownsBadge(String badgeId) => badges.any((b) => b.badgeId == badgeId);

  CloudProfile copyWith({
    String? username,
    String? displayName,
    String? bio,
    String? avatarUrl,
    String? coverUrl,
    String? ethWalletAddress,
    int? level,
    int? xp,
    String? levelTitle,
    int? spiritStones,
    int? checkinStreak,
    String? lastCheckinDate,
    bool? isSupporter,
    bool? isAdmin,
    List<UserBadgeItem>? badges,
  }) => CloudProfile(
    id: id,
    email: email,
    username: username ?? this.username,
    displayName: displayName ?? this.displayName,
    bio: bio ?? this.bio,
    avatarUrl: avatarUrl ?? this.avatarUrl,
    coverUrl: coverUrl ?? this.coverUrl,
    ethWalletAddress: ethWalletAddress ?? this.ethWalletAddress,
    level: level ?? this.level,
    xp: xp ?? this.xp,
    levelTitle: levelTitle ?? this.levelTitle,
    spiritStones: spiritStones ?? this.spiritStones,
    checkinStreak: checkinStreak ?? this.checkinStreak,
    lastCheckinDate: lastCheckinDate ?? this.lastCheckinDate,
    isSupporter: isSupporter ?? this.isSupporter,
    isAdmin: isAdmin ?? this.isAdmin,
    badges: badges ?? this.badges,
    createdAt: createdAt,
  );

  static CloudProfile? fromSupabaseJson(
    Object? raw, {
    bool? adminOverride,
    List<UserBadgeItem> badges = const [],
  }) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    if (id.isEmpty) return null;
    final email = _str(raw['email']);
    return CloudProfile(
      id: id,
      email: email,
      username: _str(raw['username']),
      displayName: _str(raw['display_name']),
      bio: _str(raw['bio']),
      avatarUrl: _str(raw['avatar_url']),
      coverUrl: _str(raw['cover_image_url']),
      ethWalletAddress: _str(raw['eth_wallet_address']),
      level: _int(raw['level'], 1),
      xp: _int(raw['xp'], 0),
      levelTitle: _str(raw['level_title'], 'Novice Reader'),
      spiritStones: _int(raw['spirit_stones'], 0),
      checkinStreak: _int(raw['checkin_streak'], 0),
      lastCheckinDate: _str(raw['last_checkin_date']),
      isSupporter: raw['is_supporter'] == true,
      isAdmin: adminOverride ?? (raw['is_admin'] == true),
      badges: badges,
      createdAt: _str(raw['created_at']),
    );
  }
}

final class LeaderboardEntry {
  const LeaderboardEntry({
    required this.userId,
    required this.username,
    required this.totalReadingTimeMinutes,
    required this.totalChaptersRead,
    required this.booksCompleted,
    required this.readingStreak,
    required this.rank,
    this.hasBadge = false,
    this.badgeType = '',
    this.isCurrentUser = false,
  });

  final String userId;
  final String username;
  final int totalReadingTimeMinutes;
  final int totalChaptersRead;
  final int booksCompleted;
  final int readingStreak;
  final int rank;
  final bool hasBadge;
  final String badgeType;
  final bool isCurrentUser;

  static LeaderboardEntry? fromSupabaseJson(
    Object? raw, {
    required int rank,
    String? currentUserId,
  }) {
    if (raw is! Map) return null;
    final uid = _str(raw['user_id']);
    if (uid.isEmpty) return null;
    return LeaderboardEntry(
      userId: uid,
      username: _str(raw['username'], 'Reader'),
      totalReadingTimeMinutes: _int(raw['total_reading_time_minutes'], 0),
      totalChaptersRead: _int(raw['total_chapters_read'], 0),
      booksCompleted: _int(raw['books_completed'], 0),
      readingStreak: _int(raw['reading_streak'], 0),
      rank: rank,
      hasBadge: raw['has_badge'] == true,
      badgeType: _str(raw['badge_type']),
      isCurrentUser: currentUserId != null && uid == currentUserId,
    );
  }
}

final class DonationLeaderboardEntry {
  const DonationLeaderboardEntry({
    required this.userId,
    required this.username,
    required this.totalDonationAmount,
    required this.badgeCount,
    required this.rank,
    this.highestBadgeRarity = '',
    this.avatarUrl = '',
    this.isCurrentUser = false,
  });

  final String userId;
  final String username;
  final double totalDonationAmount;
  final int badgeCount;
  final int rank;
  final String highestBadgeRarity;
  final String avatarUrl;
  final bool isCurrentUser;

  static DonationLeaderboardEntry? fromSupabaseJson(
    Object? raw, {
    required int rank,
    String? currentUserId,
  }) {
    if (raw is! Map) return null;
    final uid = _str(raw['user_id']);
    if (uid.isEmpty) return null;
    final amount = raw['total_donation_amount'];
    return DonationLeaderboardEntry(
      userId: uid,
      username: _str(raw['username'], 'Supporter'),
      totalDonationAmount: amount is num ? amount.toDouble() : 0,
      badgeCount: _int(raw['badge_count'], 0),
      rank: rank,
      highestBadgeRarity: _str(raw['highest_badge_rarity']),
      avatarUrl: _str(raw['avatar_url']),
      isCurrentUser: currentUserId != null && uid == currentUserId,
    );
  }
}

final class CommunityBookItem {
  const CommunityBookItem({
    required this.id,
    required this.title,
    this.author = '',
    this.description = '',
    this.cover = '',
    this.genres = const [],
    this.status = 'Ongoing',
    this.originalLanguage = 'en',
    this.availableLanguages = const [],
    this.contributorId = '',
    this.contributorName = '',
    this.viewCount = 0,
    this.chapterCount = 0,
    this.lastUpdatedMs = 0,
    this.createdAtMs = 0,
    this.isApproved = true,
  });

  final String id;
  final String title;
  final String author;
  final String description;
  final String cover;
  final List<String> genres;
  final String status;
  final String originalLanguage;
  final List<String> availableLanguages;
  final String contributorId;
  final String contributorName;
  final int viewCount;
  final int chapterCount;
  final int lastUpdatedMs;
  final int createdAtMs;
  final bool isApproved;

  static CommunityBookItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final title = _str(raw['title']);
    if (id.isEmpty || title.isEmpty) return null;
    return CommunityBookItem(
      id: id,
      title: title,
      author: _str(raw['author']),
      description: _str(raw['description']),
      cover: _str(raw['cover']),
      genres: _stringList(raw['genres']),
      status: _str(raw['status'], 'Ongoing'),
      originalLanguage: _str(raw['original_language'], 'en'),
      availableLanguages: _stringList(raw['available_languages']),
      contributorId: _str(raw['contributor_id']),
      contributorName: _str(raw['contributor_name']),
      viewCount: _int(raw['view_count'], 0),
      chapterCount: _int(raw['chapter_count'], 0),
      lastUpdatedMs: _int(raw['last_updated'], 0),
      createdAtMs: _int(raw['created_at'], 0),
      isApproved: raw['is_approved'] != false,
    );
  }
}

final class CommunityChapterItem {
  const CommunityChapterItem({
    required this.id,
    required this.bookId,
    required this.name,
    this.number = -1,
    this.content = '',
    this.language = 'en',
    this.translatorName = '',
    this.rating = 0,
    this.ratingCount = 0,
    this.createdAtMs = 0,
  });

  final String id;
  final String bookId;
  final String name;
  final double number;
  final String content;
  final String language;
  final String translatorName;
  final double rating;
  final int ratingCount;
  final int createdAtMs;

  static CommunityChapterItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final name = _str(raw['name']);
    if (id.isEmpty || name.isEmpty) return null;
    final numVal = raw['number'];
    final ratingVal = raw['rating'];
    return CommunityChapterItem(
      id: id,
      bookId: _str(raw['book_id']),
      name: name,
      number: numVal is num ? numVal.toDouble() : -1,
      content: _str(raw['content']),
      language: _str(raw['language'], 'en'),
      translatorName: _str(raw['translator_name']),
      rating: ratingVal is num ? ratingVal.toDouble() : 0,
      ratingCount: _int(raw['rating_count'], 0),
      createdAtMs: _int(raw['created_at'], 0),
    );
  }
}

final class CharacterArtItem {
  const CharacterArtItem({
    required this.id,
    required this.characterName,
    required this.bookTitle,
    this.bookAuthor = '',
    this.description = '',
    required this.imageUrl,
    this.thumbnailUrl = '',
    this.submitterId = '',
    this.submitterUsername = '',
    this.aiModel = '',
    this.prompt = '',
    this.likesCount = 0,
    this.status = ModerationStatus.approved,
    this.submittedAtMs = 0,
    this.isFeatured = false,
    this.tags = const [],
    this.rejectionReason = '',
    this.likedByMe = false,
  });

  final String id;
  final String characterName;
  final String bookTitle;
  final String bookAuthor;
  final String description;
  final String imageUrl;
  final String thumbnailUrl;
  final String submitterId;
  final String submitterUsername;
  final String aiModel;
  final String prompt;
  final int likesCount;
  final ModerationStatus status;
  final int submittedAtMs;
  final bool isFeatured;
  final List<String> tags;
  final String rejectionReason;
  final bool likedByMe;

  static CharacterArtItem? fromSupabaseJson(
    Object? raw, {
    Set<String> likedIds = const {},
  }) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final name = _str(raw['character_name']);
    if (id.isEmpty || name.isEmpty) return null;
    return CharacterArtItem(
      id: id,
      characterName: name,
      bookTitle: _str(raw['book_title']),
      bookAuthor: _str(raw['book_author']),
      description: _str(raw['description']),
      imageUrl: _str(raw['image_url']),
      thumbnailUrl: _str(raw['thumbnail_url']),
      submitterId: _str(raw['submitter_id']),
      submitterUsername: _str(raw['submitter_username']),
      aiModel: _str(raw['ai_model']),
      prompt: _str(raw['prompt']),
      likesCount: _int(raw['likes_count'], 0),
      status: ModerationStatus.parse(raw['status']),
      submittedAtMs: _int(raw['submitted_at'], 0),
      isFeatured: raw['is_featured'] == true,
      tags: _stringList(raw['tags']),
      rejectionReason: _str(raw['rejection_reason']),
      likedByMe: likedIds.contains(id),
    );
  }
}

/// Real plugin entry fetched from IReader's official plugin repository
/// `repo/index.json` (or user-configured plugin index URL).
final class FeaturePluginItem {
  const FeaturePluginItem({
    required this.id,
    required this.name,
    required this.version,
    required this.versionCode,
    required this.description,
    required this.authorName,
    required this.type,
    required this.downloadUrl,
    this.iconUrl = '',
    this.minIReaderVersion = '1.0.0',
    this.platforms = const [],
    this.monetizationType = 'FREE',
    this.price,
    this.currency = 'USD',
    this.featured = false,
    this.tags = const [],
    this.fileSize = 0,
    this.checksum = '',
  });

  final String id;
  final String name;
  final String version;
  final int versionCode;
  final String description;
  final String authorName;
  final String type;
  final String downloadUrl;
  final String iconUrl;
  final String minIReaderVersion;
  final List<String> platforms;
  final String monetizationType;
  final double? price;
  final String currency;
  final bool featured;
  final List<String> tags;
  final int fileSize;
  final String checksum;

  bool get isFree =>
      monetizationType.toUpperCase() == 'FREE' || (price ?? 0) <= 0;

  static FeaturePluginItem? fromIndexJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final name = _str(raw['name']);
    if (id.isEmpty || name.isEmpty) return null;
    final author = raw['author'];
    final authorName = author is Map
        ? _str(author['name'], 'IReader')
        : _str(author, 'IReader');
    final monetization = raw['monetization'];
    final monType = monetization is Map
        ? _str(monetization['type'], 'FREE')
        : 'FREE';
    final rawPrice = monetization is Map ? monetization['price'] : null;
    final monCurrency = monetization is Map
        ? _str(monetization['currency'], 'USD')
        : 'USD';
    return FeaturePluginItem(
      id: id,
      name: name,
      version: _str(raw['version'], '1.0.0'),
      versionCode: _int(raw['versionCode'], 1),
      description: _str(raw['description']),
      authorName: authorName,
      type: _str(raw['type'], 'FEATURE'),
      downloadUrl: _str(raw['downloadUrl']),
      iconUrl: _str(raw['iconUrl']),
      minIReaderVersion: _str(raw['minIReaderVersion'], '1.0.0'),
      platforms: _stringList(raw['platforms']),
      monetizationType: monType,
      price: rawPrice is num ? rawPrice.toDouble() : null,
      currency: monCurrency,
      featured: raw['featured'] == true,
      tags: _stringList(raw['tags']),
      fileSize: _int(raw['fileSize'], 0),
      checksum: _str(raw['checksum']),
    );
  }
}

final class SpiritStoneTransaction {
  const SpiritStoneTransaction({
    required this.id,
    required this.amount,
    required this.type,
    required this.description,
    this.referenceId = '',
    this.createdAt = '',
  });

  final String id;
  final int amount;
  final String type;
  final String description;
  final String referenceId;
  final String createdAt;

  static SpiritStoneTransaction? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final amount = raw['amount'];
    if (amount is! num) return null;
    return SpiritStoneTransaction(
      id: _str(raw['id'], '${raw['created_at'] ?? ''}-${amount.toInt()}'),
      amount: amount.toInt(),
      type: _str(raw['type'], 'TRANSACTION'),
      description: _str(raw['description']),
      referenceId: _str(raw['reference_id']),
      createdAt: _str(raw['created_at']),
    );
  }
}

final class DailyCheckinResult {
  const DailyCheckinResult({
    required this.alreadyClaimed,
    required this.streakDay,
    required this.reward,
  });

  final bool alreadyClaimed;
  final int streakDay;
  final int reward;
}

final class PaymentProofItem {
  const PaymentProofItem({
    required this.id,
    required this.userId,
    required this.badgeId,
    required this.transactionId,
    required this.paymentMethod,
    this.proofImageUrl = '',
    required this.status,
    this.submittedAt = '',
    this.reviewedAt = '',
    this.reviewedBy = '',
  });

  final String id;
  final String userId;
  final String badgeId;
  final String transactionId;
  final String paymentMethod;
  final String proofImageUrl;
  final ModerationStatus status;
  final String submittedAt;
  final String reviewedAt;
  final String reviewedBy;

  static PaymentProofItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    if (id.isEmpty) return null;
    return PaymentProofItem(
      id: id,
      userId: _str(raw['user_id']),
      badgeId: _str(raw['badge_id']),
      transactionId: _str(raw['transaction_id']),
      paymentMethod: _str(raw['payment_method']),
      proofImageUrl: _str(raw['proof_image_url']),
      status: ModerationStatus.parse(raw['status']),
      submittedAt: _str(raw['submitted_at']),
      reviewedAt: _str(raw['reviewed_at']),
      reviewedBy: _str(raw['reviewed_by']),
    );
  }
}

final class DeveloperPluginItem {
  const DeveloperPluginItem({
    required this.id,
    required this.developerId,
    required this.pluginId,
    required this.pluginName,
    required this.pluginVersion,
    this.description = '',
    this.monetizationType = 'FREE',
    this.price,
    this.currency = 'USD',
    this.maxGrants = 10,
    this.isPublished = false,
    this.createdAt = '',
  });

  final String id;
  final String developerId;
  final String pluginId;
  final String pluginName;
  final String pluginVersion;
  final String description;
  final String monetizationType;
  final double? price;
  final String currency;
  final int maxGrants;
  final bool isPublished;
  final String createdAt;

  static DeveloperPluginItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final pluginId = _str(raw['plugin_id']);
    final pluginName = _str(raw['plugin_name']);
    if (pluginId.isEmpty || pluginName.isEmpty) return null;
    final rawPrice = raw['price'];
    return DeveloperPluginItem(
      id: _str(raw['id'], pluginId),
      developerId: _str(raw['developer_id']),
      pluginId: pluginId,
      pluginName: pluginName,
      pluginVersion: _str(raw['plugin_version'], '1.0.0'),
      description: _str(raw['description']),
      monetizationType: _str(raw['monetization_type'], 'FREE'),
      price: rawPrice is num ? rawPrice.toDouble() : null,
      currency: _str(raw['currency'], 'USD'),
      maxGrants: _int(raw['max_grants'], 10),
      isPublished: raw['is_published'] == true,
      createdAt: _str(raw['created_at']),
    );
  }
}

final class AdminUserItem {
  const AdminUserItem({
    required this.id,
    required this.email,
    this.username = '',
    this.createdAt = '',
    this.isAdmin = false,
    this.isSupporter = false,
  });

  final String id;
  final String email;
  final String username;
  final String createdAt;
  final bool isAdmin;
  final bool isSupporter;

  static AdminUserItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    if (id.isEmpty) return null;
    return AdminUserItem(
      id: id,
      email: _str(raw['email']),
      username: _str(raw['username']),
      createdAt: _str(raw['created_at']),
      isAdmin: raw['is_admin'] == true,
      isSupporter: raw['is_supporter'] == true,
    );
  }
}

final class CommunityAnnouncementItem {
  const CommunityAnnouncementItem({
    required this.id,
    required this.title,
    required this.body,
    this.discordMessageUrl = '',
    this.postedAt = '',
  });

  final String id;
  final String title;
  final String body;
  final String discordMessageUrl;
  final String postedAt;

  static CommunityAnnouncementItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _str(raw['id']);
    final title = _str(raw['title']);
    final body = _str(raw['body']);
    if (id.isEmpty || (title.isEmpty && body.isEmpty)) return null;
    return CommunityAnnouncementItem(
      id: id,
      title: title.isNotEmpty ? title : 'Announcement',
      body: body,
      discordMessageUrl: _str(raw['discord_message_url']),
      postedAt: _str(raw['posted_at']),
    );
  }
}

final class DiscordLiveStatus {
  const DiscordLiveStatus({
    required this.guildName,
    required this.onlineCount,
    this.inviteUrl = '',
  });

  final String guildName;
  final int onlineCount;
  final String inviteUrl;
}

final class RemoteBookReviewItem {
  const RemoteBookReviewItem({
    required this.id,
    required this.userId,
    required this.bookTitle,
    required this.rating,
    required this.reviewText,
    this.username = '',
    this.helpfulCount = 0,
    this.createdAt = '',
  });

  final String id;
  final String userId;
  final String bookTitle;
  final int rating;
  final String reviewText;
  final String username;
  final int helpfulCount;
  final String createdAt;

  static RemoteBookReviewItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final title = _str(raw['book_title']);
    final text = _str(raw['review_text']);
    final rating = _int(raw['rating'], 0);
    if (title.isEmpty || text.isEmpty || rating < 1 || rating > 5) return null;
    final users = raw['users'];
    final uname = users is Map
        ? _str(users['username'])
        : _str(raw['username']);
    return RemoteBookReviewItem(
      id: _str(raw['id'], '${raw['user_id'] ?? ''}-$title'),
      userId: _str(raw['user_id']),
      bookTitle: title,
      rating: rating,
      reviewText: text,
      username: uname,
      helpfulCount: _int(raw['helpful_count'], 0),
      createdAt: _str(raw['created_at']),
    );
  }
}

final class RemoteChapterReviewItem {
  const RemoteChapterReviewItem({
    required this.id,
    required this.userId,
    required this.bookTitle,
    required this.chapterName,
    required this.rating,
    required this.reviewText,
    this.username = '',
    this.createdAt = '',
  });

  final String id;
  final String userId;
  final String bookTitle;
  final String chapterName;
  final int rating;
  final String reviewText;
  final String username;
  final String createdAt;

  static RemoteChapterReviewItem? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final title = _str(raw['book_title']);
    final chapter = _str(raw['chapter_name']);
    final text = _str(raw['review_text']);
    final rating = _int(raw['rating'], 0);
    if (title.isEmpty ||
        chapter.isEmpty ||
        text.isEmpty ||
        rating < 1 ||
        rating > 5) {
      return null;
    }
    final users = raw['users'];
    final uname = users is Map
        ? _str(users['username'])
        : _str(raw['username']);
    return RemoteChapterReviewItem(
      id: _str(raw['id'], '${raw['user_id'] ?? ''}-$chapter'),
      userId: _str(raw['user_id']),
      bookTitle: title,
      chapterName: chapter,
      rating: rating,
      reviewText: text,
      username: uname,
      createdAt: _str(raw['created_at']),
    );
  }
}

final class RemoteGlossaryEntry {
  const RemoteGlossaryEntry({
    required this.id,
    required this.bookKey,
    required this.bookTitle,
    required this.sourceTerm,
    required this.targetTerm,
    this.termType = 'custom',
    this.notes = '',
    this.sourceLanguage = 'auto',
    this.targetLanguage = 'en',
    this.isPublic = false,
    this.upvotes = 0,
    this.isVerified = false,
  });

  final String id;
  final String bookKey;
  final String bookTitle;
  final String sourceTerm;
  final String targetTerm;
  final String termType;
  final String notes;
  final String sourceLanguage;
  final String targetLanguage;
  final bool isPublic;
  final int upvotes;
  final bool isVerified;

  static RemoteGlossaryEntry? fromSupabaseJson(Object? raw) {
    if (raw is! Map) return null;
    final source = _str(raw['source_term']);
    final target = _str(raw['target_term']);
    if (source.isEmpty || target.isEmpty) return null;
    return RemoteGlossaryEntry(
      id: _str(raw['id'], '$source->$target'),
      bookKey: _str(raw['book_key'], 'global'),
      bookTitle: _str(raw['book_title'], 'Global'),
      sourceTerm: source,
      targetTerm: target,
      termType: _str(raw['term_type'], 'custom'),
      notes: _str(raw['notes']),
      sourceLanguage: _str(raw['source_language'], 'auto'),
      targetLanguage: _str(raw['target_language'], 'en'),
      isPublic: raw['is_public'] == true,
      upvotes: _int(raw['upvotes'], 0),
      isVerified: raw['is_verified'] == true,
    );
  }
}

final class RemoteAchievementItem {
  const RemoteAchievementItem({
    required this.id,
    required this.name,
    required this.description,
    this.icon = '',
    this.category = '',
    this.tier = 'BRONZE',
    this.metric = '',
    this.threshold = 1,
    this.rewardXp = 0,
    this.rewardStones = 0,
    this.progress = 0,
    this.isCompleted = false,
    this.earnedAt = '',
  });

  final String id;
  final String name;
  final String description;
  final String icon;
  final String category;
  final String tier;
  final String metric;
  final int threshold;
  final int rewardXp;
  final int rewardStones;
  final int progress;
  final bool isCompleted;
  final String earnedAt;

  static RemoteAchievementItem? fromSupabaseJson(
    Object? raw, {
    int progress = 0,
    bool isCompleted = false,
    String earnedAt = '',
  }) {
    if (raw is! Map) return null;
    final id = _str(raw['id'], _str(raw['achievement_id']));
    final name = _str(raw['name']);
    if (id.isEmpty || name.isEmpty) return null;
    return RemoteAchievementItem(
      id: id,
      name: name,
      description: _str(raw['description']),
      icon: _str(raw['icon']),
      category: _str(raw['category']),
      tier: _str(raw['tier'], 'BRONZE'),
      metric: _str(raw['metric']),
      threshold: _int(raw['threshold'], 1),
      rewardXp: _int(raw['reward_xp'], 0),
      rewardStones: _int(raw['reward_stones'], 0),
      progress: progress,
      isCompleted: isCompleted,
      earnedAt: earnedAt,
    );
  }
}

final class CommunityHubSnapshot {
  const CommunityHubSnapshot({
    required this.supabaseConfigured,
    required this.supabaseUrl,
    this.profile,
    this.discordStatus,
    this.announcements = const [],
    this.errorMessage,
  });

  final bool supabaseConfigured;
  final String supabaseUrl;
  final CloudProfile? profile;
  final DiscordLiveStatus? discordStatus;
  final List<CommunityAnnouncementItem> announcements;
  final String? errorMessage;

  bool get signedIn => profile != null;
}

String _str(Object? v, [String fallback = '']) =>
    v is String && v.isNotEmpty ? v : fallback;

int _int(Object? v, [int fallback = 0]) =>
    v is num ? v.toInt() : int.tryParse('$v') ?? fallback;

List<String> _stringList(Object? v) {
  if (v is! List) return const [];
  return [
    for (final item in v)
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}
