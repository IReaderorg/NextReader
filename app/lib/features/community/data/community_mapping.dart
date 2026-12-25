part of 'engine_community_repository.dart';

CommunityIssue _issue(String code) {
  const prefix = 'community.';
  if (!code.startsWith(prefix)) return CommunityIssue.unavailable;
  return CommunityIssue.values.asNameMap()[code.substring(prefix.length)] ??
      CommunityIssue.unavailable;
}

UserBadgeItem _userBadgeItem(wire.UserBadgeItem value) => UserBadgeItem(
  badgeId: value.badgeId,
  name: value.name,
  description: value.description,
  icon: value.icon,
  category: value.category,
  rarity: value.rarity,
  imageUrl: value.imageUrl,
  kind: value.kind,
  earnedAt: value.earnedAt,
  isPrimary: value.isPrimary,
  isFeatured: value.isFeatured,
);

BadgeCatalogItem _badgeCatalogItem(wire.BadgeCatalogItem value) =>
    BadgeCatalogItem(
      id: value.id,
      name: value.name,
      description: value.description,
      icon: value.icon,
      category: value.category,
      rarity: value.rarity,
      kind: value.kind,
      imageUrl: value.imageUrl,
      price: value.price,
      costSpiritStones: value.costSpiritStones,
      isAvailable: value.isAvailable,
      isCosmetic: value.isCosmetic,
      isPurchasable: value.isPurchasable,
    );

CloudProfile _cloudProfile(wire.CloudProfile value) => CloudProfile(
  id: value.id,
  email: value.email,
  username: value.username,
  displayName: value.displayName,
  bio: value.bio,
  avatarUrl: value.avatarUrl,
  coverUrl: value.coverUrl,
  ethWalletAddress: value.ethWalletAddress,
  level: value.level,
  xp: value.xp,
  levelTitle: value.levelTitle,
  activeTitleId: value.activeTitleId,
  activeTitleName: value.activeTitleName,
  spiritStones: value.spiritStones,
  checkinStreak: value.checkinStreak,
  lastCheckinDate: value.lastCheckinDate,
  isSupporter: value.isSupporter,
  isAdmin: value.isAdmin,
  badges: List.unmodifiable(value.badges.map(_userBadgeItem)),
  createdAt: value.createdAt,
  effectiveName: value.effectiveName,
  hasDeveloperAccess: value.hasDeveloperAccess,
);

LeaderboardEntry _leaderboardEntry(wire.LeaderboardEntry value) =>
    LeaderboardEntry(
      userId: value.userId,
      username: value.username,
      totalReadingTimeMinutes: value.totalReadingTimeMinutes,
      level: value.level,
      levelTitle: value.levelTitle,
      xp: value.xp,
      xpToNextLevel: value.xpToNextLevel,
      tier: value.tier,
      totalChaptersRead: value.totalChaptersRead,
      booksCompleted: value.booksCompleted,
      readingStreak: value.readingStreak,
      rank: value.rank,
      hasBadge: value.hasBadge,
      badgeType: value.badgeType,
      isCurrentUser: value.isCurrentUser,
    );

DonationLeaderboardEntry _donationLeaderboardEntry(
  wire.DonationLeaderboardEntry value,
) => DonationLeaderboardEntry(
  userId: value.userId,
  username: value.username,
  totalDonationAmount: value.totalDonationAmount,
  badges: value.badges == null
      ? null
      : List.unmodifiable(
          value.badges!.map(
            (badge) => DonorBadgeInfo(
              badgeId: badge.badgeId,
              badgeName: badge.badgeName,
              badgeIcon: badge.badgeIcon,
              badgeRarity: badge.badgeRarity,
              price: badge.price,
              earnedAt: badge.earnedAt,
            ),
          ),
        ),
  badgeCount: value.badgeCount,
  rank: value.rank,
  highestBadgeRarity: value.highestBadgeRarity,
  avatarUrl: value.avatarUrl,
  isCurrentUser: value.isCurrentUser,
);

CommunityBookItem _communityBookItem(wire.CommunityBookItem value) =>
    CommunityBookItem(
      id: value.id,
      title: value.title,
      author: value.author,
      description: value.description,
      cover: value.cover,
      genres: List.unmodifiable(value.genres),
      status: value.status,
      originalLanguage: value.originalLanguage,
      availableLanguages: List.unmodifiable(value.availableLanguages),
      contributorId: value.contributorId,
      contributorName: value.contributorName,
      viewCount: value.viewCount,
      chapterCount: value.chapterCount,
      lastUpdatedMs: value.lastUpdatedMs,
      createdAtMs: value.createdAtMs,
      isApproved: value.isApproved,
    );

CommunityChapterItem _communityChapterItem(wire.CommunityChapterItem value) =>
    CommunityChapterItem(
      id: value.id,
      bookId: value.bookId,
      name: value.name,
      number: value.number,
      content: value.content,
      language: value.language,
      translatorName: value.translatorName,
      rating: value.rating,
      ratingCount: value.ratingCount,
      createdAtMs: value.createdAtMs,
    );

CharacterArtItem _characterArtItem(wire.CharacterArtItem value) =>
    CharacterArtItem(
      id: value.id,
      characterName: value.characterName,
      bookTitle: value.bookTitle,
      bookAuthor: value.bookAuthor,
      description: value.description,
      imageUrl: value.imageUrl,
      thumbnailUrl: value.thumbnailUrl,
      submitterId: value.submitterId,
      submitterUsername: value.submitterUsername,
      aiModel: value.aiModel,
      prompt: value.prompt,
      likesCount: value.likesCount,
      status:
          ModerationStatus.values.asNameMap()[value.status.name] ??
          ModerationStatus.pending,
      submittedAtMs: value.submittedAtMs,
      isFeatured: value.isFeatured,
      tags: List.unmodifiable(value.tags),
      rejectionReason: value.rejectionReason,
      likedByMe: value.likedByMe,
    );

FeaturePluginItem _featurePluginItem(wire.FeaturePluginItem value) =>
    FeaturePluginItem(
      id: value.id,
      name: value.name,
      version: value.version,
      versionCode: value.versionCode,
      description: value.description,
      authorName: value.authorName,
      kind: value.kind,
      downloadUrl: value.downloadUrl,
      iconUrl: value.iconUrl,
      minIReaderVersion: value.minIReaderVersion,
      platforms: List.unmodifiable(value.platforms),
      monetizationType: value.monetizationType,
      price: value.price,
      currency: value.currency,
      featured: value.featured,
      tags: List.unmodifiable(value.tags),
      fileSize: value.fileSize,
      checksum: value.checksum,
      isFree: value.isFree,
      filterType: value.filterType,
    );

SpiritStoneTransaction _spiritStoneTransaction(
  wire.SpiritStoneTransaction value,
) => SpiritStoneTransaction(
  id: value.id,
  amount: value.amount,
  kind: value.kind,
  description: value.description,
  referenceId: value.referenceId,
  createdAt: value.createdAt,
);

DailyCheckinResult _dailyCheckinResult(wire.DailyCheckinResult value) =>
    DailyCheckinResult(
      alreadyClaimed: value.alreadyClaimed,
      streakDay: value.streakDay,
      reward: value.reward,
    );

PaymentProofItem _paymentProofItem(wire.PaymentProofItem value) =>
    PaymentProofItem(
      id: value.id,
      userId: value.userId,
      badgeId: value.badgeId,
      transactionId: value.transactionId,
      paymentMethod: value.paymentMethod,
      proofImageUrl: value.proofImageUrl,
      status:
          ModerationStatus.values.asNameMap()[value.status.name] ??
          ModerationStatus.pending,
      submittedAt: value.submittedAt,
      reviewedAt: value.reviewedAt,
      reviewedBy: value.reviewedBy,
    );

DeveloperPluginItem _developerPluginItem(wire.DeveloperPluginItem value) =>
    DeveloperPluginItem(
      id: value.id,
      developerId: value.developerId,
      pluginId: value.pluginId,
      pluginName: value.pluginName,
      pluginVersion: value.pluginVersion,
      description: value.description,
      monetizationType: value.monetizationType,
      price: value.price,
      currency: value.currency,
      maxGrants: value.maxGrants,
      isPublished: value.isPublished,
      createdAt: value.createdAt,
    );

AdminUserItem _adminUserItem(wire.AdminUserItem value) => AdminUserItem(
  id: value.id,
  email: value.email,
  username: value.username,
  createdAt: value.createdAt,
  isAdmin: value.isAdmin,
  isSupporter: value.isSupporter,
);

CommunityAnnouncementItem _communityAnnouncementItem(
  wire.CommunityAnnouncementItem value,
) => CommunityAnnouncementItem(
  id: value.id,
  title: value.title,
  body: value.body,
  discordMessageUrl: value.discordMessageUrl,
  postedAt: value.postedAt,
);

DiscordLiveStatus _discordLiveStatus(wire.DiscordLiveStatus value) =>
    DiscordLiveStatus(
      guildName: value.guildName,
      onlineCount: value.onlineCount,
      inviteUrl: value.inviteUrl,
    );

RemoteBookReviewItem _remoteBookReviewItem(wire.RemoteBookReviewItem value) =>
    RemoteBookReviewItem(
      id: value.id,
      userId: value.userId,
      bookTitle: value.bookTitle,
      rating: value.rating,
      reviewText: value.reviewText,
      username: value.username,
      helpfulCount: value.helpfulCount,
      createdAt: value.createdAt,
    );

RemoteChapterReviewItem _remoteChapterReviewItem(
  wire.RemoteChapterReviewItem value,
) => RemoteChapterReviewItem(
  id: value.id,
  userId: value.userId,
  bookTitle: value.bookTitle,
  chapterName: value.chapterName,
  rating: value.rating,
  reviewText: value.reviewText,
  username: value.username,
  createdAt: value.createdAt,
);

RemoteGlossaryEntry _remoteGlossaryEntry(wire.RemoteGlossaryEntry value) =>
    RemoteGlossaryEntry(
      id: value.id,
      bookKey: value.bookKey,
      bookTitle: value.bookTitle,
      sourceTerm: value.sourceTerm,
      targetTerm: value.targetTerm,
      termType: value.termType,
      notes: value.notes,
      sourceLanguage: value.sourceLanguage,
      targetLanguage: value.targetLanguage,
      isPublic: value.isPublic,
      upvotes: value.upvotes,
      isVerified: value.isVerified,
    );

RemoteAchievementItem _remoteAchievementItem(
  wire.RemoteAchievementItem value,
) => RemoteAchievementItem(
  id: value.id,
  name: value.name,
  description: value.description,
  icon: value.icon,
  category: value.category,
  tier: value.tier,
  metric: value.metric,
  threshold: value.threshold,
  rewardXp: value.rewardXp,
  rewardStones: value.rewardStones,
  progress: value.progress,
  isCompleted: value.isCompleted,
  earnedAt: value.earnedAt,
);

CommunityHubSnapshot _communityHubSnapshot(wire.CommunityHubSnapshot value) =>
    CommunityHubSnapshot(
      supabaseConfigured: value.supabaseConfigured,
      supabaseUrl: value.supabaseUrl,
      profile: value.profile == null ? null : _cloudProfile(value.profile!),
      discordStatus: value.discordStatus == null
          ? null
          : _discordLiveStatus(value.discordStatus!),
      announcements: List.unmodifiable(
        value.announcements.map(_communityAnnouncementItem),
      ),
      issue: value.issue == null ? null : _issue(value.issue!),
      originMismatch: value.originMismatch,
    );
