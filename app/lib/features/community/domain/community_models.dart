/// Public supporter page shared by the community store and wallet.
const communityDonationUrl = 'https://kazemcodes.netlify.app';

/// Immutable display values returned by the community service.
enum ModerationStatus { pending, approved, rejected }

enum LeaderboardKind { reading, donations }

enum CommunityIssue {
  unconfigured,
  review,
  origin,
  storage,
  unavailable,
  timeout,
  tooLarge,
  invalidResponse,
  stale,
  busy,
  credentials,
  signedOut,
  forbidden,
  adminOnly,
  developerOnly,
  rejected,
  conflict,
  notFound,
  consent,
  email,
  password,
  username,
  wallet,
  url,
  pluginId,
  pluginName,
  pluginVersion,
  bookTitle,
  chapterContent,
  rating,
  character,
  proof,
  announcement,
  reviewText,
  term,
  spend,
  partial,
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
    this.kind = 'ACHIEVEMENT',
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
  final String kind;
  final String earnedAt;
  final bool isPrimary;
  final bool isFeatured;
}

final class BadgeCatalogItem {
  const BadgeCatalogItem({
    required this.id,
    required this.name,
    required this.description,
    required this.icon,
    required this.category,
    required this.rarity,
    required this.kind,
    this.imageUrl = '',
    this.price,
    this.costSpiritStones,
    this.isAvailable = true,
    this.isCosmetic = false,
    this.isPurchasable = false,
  });

  final String id;
  final String name;
  final String description;
  final String icon;
  final String category;
  final String rarity;
  final String kind;
  final String imageUrl;
  final double? price;
  final int? costSpiritStones;
  final bool isAvailable;
  final bool isCosmetic;
  final bool isPurchasable;
}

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
    this.levelTitle = '',
    this.activeTitleId = '',
    this.activeTitleName = '',
    this.spiritStones = 0,
    this.checkinStreak = 0,
    this.lastCheckinDate = '',
    this.isSupporter = false,
    this.isAdmin = false,
    this.badges = const [],
    this.createdAt = '',
    this.effectiveName = '',
    this.hasDeveloperAccess = false,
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
  final String activeTitleId;
  final String activeTitleName;
  final int spiritStones;
  final int checkinStreak;
  final String lastCheckinDate;
  final bool isSupporter;
  final bool isAdmin;
  final List<UserBadgeItem> badges;
  final String createdAt;
  final String effectiveName;
  final bool hasDeveloperAccess;

  static final _isoDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  /// Matches Supabase `public.checkin_daily()`, which compares `last_checkin_date`
  /// against Postgres UTC `CURRENT_DATE`.
  bool checkedInToday({DateTime? now}) {
    final raw = lastCheckinDate.trim();
    if (raw.isEmpty) return false;
    final current = (now ?? DateTime.now()).toUtc();
    final today = DateTime.utc(current.year, current.month, current.day);
    final DateTime claimDay;
    final dateOnly = _isoDatePattern.firstMatch(raw);
    if (dateOnly != null) {
      final year = int.parse(dateOnly.group(1)!);
      final month = int.parse(dateOnly.group(2)!);
      final day = int.parse(dateOnly.group(3)!);
      final parsed = DateTime.utc(year, month, day);
      if (parsed.year != year || parsed.month != month || parsed.day != day) {
        return false;
      }
      claimDay = parsed;
    } else {
      final parsed = DateTime.tryParse(raw)?.toUtc();
      if (parsed == null) return false;
      claimDay = DateTime.utc(parsed.year, parsed.month, parsed.day);
    }
    return !claimDay.isBefore(today);
  }
}

typedef ProfileComment = ({
  String author,
  bool own,
  String text,
  int likes,
  String createdAt,
});

typedef ProfileActivityItem = ({
  String id,
  String activityType,
  String? bookId,
  String? bookTitle,
  int? chapterNumber,
  String description,
  String createdAt,
});

typedef ProfileSocial = ({
  List<ProfileActivityItem>? recentActivity,
  int? followers,
  int? following,
  List<ProfileComment>? comments,
});

typedef ProfileSummary = ({
  int hours,
  int books,
  int chapters,
  int streak,
  int level,
  int xp,
  double progress,
});

final class LeaderboardEntry {
  const LeaderboardEntry({
    required this.userId,
    required this.username,
    required this.totalReadingTimeMinutes,
    this.level = 1,
    this.levelTitle = '',
    this.xp = 0,
    this.xpToNextLevel = 0,
    this.tier = '',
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
  final int level;
  final String levelTitle;
  final int xp;
  final int xpToNextLevel;
  final String tier;
  final int totalChaptersRead;
  final int booksCompleted;
  final int readingStreak;
  final int rank;
  final bool hasBadge;
  final String badgeType;
  final bool isCurrentUser;
}

final class DonorBadgeInfo {
  const DonorBadgeInfo({
    required this.badgeId,
    required this.badgeName,
    required this.badgeIcon,
    required this.badgeRarity,
    required this.price,
    required this.earnedAt,
  });

  final String badgeId;
  final String badgeName;
  final String badgeIcon;
  final String badgeRarity;
  final double price;
  final String earnedAt;
}

final class DonationLeaderboardEntry {
  const DonationLeaderboardEntry({
    required this.userId,
    required this.username,
    required this.totalDonationAmount,
    this.badges,
    required this.badgeCount,
    required this.rank,
    this.highestBadgeRarity = '',
    this.avatarUrl = '',
    this.isCurrentUser = false,
  });

  final String userId;
  final String username;
  final double totalDonationAmount;
  final List<DonorBadgeInfo>? badges;
  final int badgeCount;
  final int rank;
  final String highestBadgeRarity;
  final String avatarUrl;
  final bool isCurrentUser;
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
}

final class FeaturePluginItem {
  const FeaturePluginItem({
    required this.id,
    required this.name,
    required this.version,
    required this.versionCode,
    required this.description,
    required this.authorName,
    required this.kind,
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
    this.isFree = false,
    this.filterType = '',
  });

  final String id;
  final String name;
  final String version;
  final int versionCode;
  final String description;
  final String authorName;
  final String kind;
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
  final bool isFree;
  final String filterType;
}

final class SpiritStoneTransaction {
  const SpiritStoneTransaction({
    required this.id,
    required this.amount,
    required this.kind,
    required this.description,
    this.referenceId = '',
    this.createdAt = '',
  });

  final String id;
  final int amount;
  final String kind;
  final String description;
  final String referenceId;
  final String createdAt;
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
}

final class CommunityHubSnapshot {
  const CommunityHubSnapshot({
    required this.supabaseConfigured,
    required this.supabaseUrl,
    this.profile,
    this.discordStatus,
    this.announcements = const [],
    this.issue,
    this.originMismatch = false,
  });

  final bool supabaseConfigured;
  final String supabaseUrl;
  final CloudProfile? profile;
  final DiscordLiveStatus? discordStatus;
  final List<CommunityAnnouncementItem> announcements;
  final CommunityIssue? issue;
  final bool originMismatch;
}
