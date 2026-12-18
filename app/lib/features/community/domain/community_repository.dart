import 'community_models.dart';

/// Thrown when a role restriction, entitlement check, or balance check fails.
final class CommunityAccessException implements Exception {
  const CommunityAccessException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Built-in non-source feature store catalog (themes, typography packs, audio
/// presets, and supporter badges). Zero novel sources or scraping repos here.
const List<FeatureStoreItem> communityFeatureCatalog = [
  FeatureStoreItem(
    id: 'pack.serif_typography',
    name: 'Editorial Typography Pack',
    description: 'Extra quote card styles, drop-cap presets, and classic book spacing profiles.',
    category: FeatureCategory.readerTools,
    costStones: 0,
    version: '1.0.0',
  ),
  FeatureStoreItem(
    id: 'pack.amber_eink_theme',
    name: 'Warm Parchment & E-Ink Pro',
    description:
        'Low-glare parchment presets and high-contrast monochrome ink cards.',
    category: FeatureCategory.themes,
    costStones: 60,
    version: '1.1.0',
  ),
  FeatureStoreItem(
    id: 'pack.audio_studio_presets',
    name: 'Audio Studio Neural Presets',
    description: 'Curated Piper & Kokoro voice tuning templates for long-form listening.',
    category: FeatureCategory.audioPacks,
    costStones: 90,
    version: '1.0.2',
  ),
  FeatureStoreItem(
    id: 'pack.cloud_profile_frame',
    name: 'Chronicler Profile Frame',
    description: 'Golden profile crest displayed on your Cloud Profile and Leaderboard card.',
    category: FeatureCategory.supporterPerks,
    costStones: 120,
    version: '1.0.0',
  ),
  FeatureStoreItem(
    id: 'pack.dev_sdk_inspector',
    name: 'WASM SDK Manifest Inspector',
    description: 'Advanced ABI v1 package checklist and SHA-256 release verification tools.',
    category: FeatureCategory.readerTools,
    costStones: 0,
    version: '1.0.0',
    requiresRole: CommunityRole.developer,
  ),
];

/// Supporter donation tiers (transparent Spirit Stones supporter pledges;
/// never charges real money inside the app).
const List<
  ({String id, String title, int stones, String badge, String summary})
>
supporterDonationTiers = [
  (
    id: 'supporter.lantern',
    title: 'Lantern Keeper',
    stones: 50,
    badge: 'Lantern Supporter',
    summary:
        'Pledge 50 Spirit Stones to support open-source reader maintenance.',
  ),
  (
    id: 'supporter.scribe',
    title: 'Archive Scribe',
    stones: 150,
    badge: 'Archive Scribe',
    summary: 'Pledge 150 Spirit Stones to unlock the Archive Scribe crest.',
  ),
  (
    id: 'supporter.patron',
    title: 'Grand Patron',
    stones: 300,
    badge: 'Grand Patron',
    summary:
        'Pledge 300 Spirit Stones to unlock the Grand Patron supporter tier.',
  ),
];

/// Pure-Dart role, entitlement, and manifest validation rules.
final class CommunityAccessControl {
  const CommunityAccessControl._();

  static void requireDeveloper(CloudProfile profile) {
    if (!profile.role.canAccessDeveloperPortal) {
      throw const CommunityAccessException(
        'Developer Portal requires the Developer or Admin role.',
      );
    }
  }

  static void requireModerator(CloudProfile profile) {
    if (!profile.role.canModerateContent) {
      throw const CommunityAccessException(
        'Moderation tools require the Moderator or Admin role.',
      );
    }
  }

  static void requireAdmin(CloudProfile profile) {
    if (!profile.role.canManageRoles) {
      throw const CommunityAccessException(
        'Role and entitlement administration requires the Admin role.',
      );
    }
  }

  static void verifyUnlockEligibility({
    required CloudProfile profile,
    required FeatureStoreItem item,
    required int balance,
  }) {
    if (profile.hasEntitlement(item.id)) {
      throw const CommunityAccessException('This feature is already unlocked.');
    }
    if (item.requiresRole != null &&
        profile.role != item.requiresRole &&
        profile.role != CommunityRole.admin) {
      throw CommunityAccessException(
        'Requires the ${item.requiresRole!.label} or Admin role.',
      );
    }
    if (balance < item.costStones) {
      throw CommunityAccessException(
        'Need ${item.costStones} Spirit Stones (current balance: $balance).',
      );
    }
  }

  static String? validateWasmSubmission({
    required String packageId,
    required String name,
    required String version,
    required int abiVersion,
    required String sha256,
  }) {
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{2,63}$').hasMatch(packageId.trim())) {
      return 'Package ID must be 3–64 lowercase letters, digits, dots, underscores, or hyphens.';
    }
    if (name.trim().length < 2) {
      return 'Enter a package display name (at least 2 characters).';
    }
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version.trim())) {
      return 'Use semantic versioning (e.g. 1.0.0).';
    }
    if (abiVersion != 1) {
      return 'Only NextReader WASM ABI v1 is supported.';
    }
    if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256.trim())) {
      return 'Enter a valid 64-character hex SHA-256 checksum.';
    }
    return null;
  }

  static String? validateArtUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return 'Use an HTTPS image URL, or leave blank for a generated card.';
    }
    return null;
  }
}

/// Builds a ranked leaderboard combining community benchmarks with the user's
/// live local reading stats.
List<LeaderboardEntry> buildCommunityLeaderboard({
  required CloudProfile profile,
  required LeaderboardWindow window,
  required int userReadingMinutes,
  required int userChaptersRead,
  required int userStreakDays,
  required int userXp,
}) {
  final scale = switch (window) {
    LeaderboardWindow.weekly => 1,
    LeaderboardWindow.monthly => 4,
    LeaderboardWindow.allTime => 16,
  };
  final entries = <LeaderboardEntry>[
    LeaderboardEntry(
      profileId: 'comm-1',
      displayName: 'Linnea Sol',
      handle: '@linnea',
      role: CommunityRole.translator,
      readingMinutes: 260 * scale,
      chaptersRead: 38 * scale,
      streakDays: 14,
      xp: 980 * scale,
    ),
    LeaderboardEntry(
      profileId: 'comm-2',
      displayName: 'Kaito Ren',
      handle: '@kaito_dev',
      role: CommunityRole.developer,
      readingMinutes: 195 * scale,
      chaptersRead: 29 * scale,
      streakDays: 9,
      xp: 740 * scale,
    ),
    LeaderboardEntry(
      profileId: 'comm-3',
      displayName: 'Sora Vale',
      handle: '@soravale',
      role: CommunityRole.moderator,
      readingMinutes: 140 * scale,
      chaptersRead: 21 * scale,
      streakDays: 6,
      xp: 520 * scale,
    ),
    LeaderboardEntry(
      profileId: 'comm-4',
      displayName: 'Mina Ash',
      handle: '@mina_reads',
      role: CommunityRole.reader,
      readingMinutes: 75 * scale,
      chaptersRead: 11 * scale,
      streakDays: 3,
      xp: 280 * scale,
    ),
    LeaderboardEntry(
      profileId: profile.id,
      displayName: profile.displayName,
      handle: profile.handle,
      role: profile.role,
      readingMinutes: userReadingMinutes,
      chaptersRead: userChaptersRead,
      streakDays: userStreakDays,
      xp: userXp,
      isCurrentUser: true,
    ),
  ];

  entries.sort((a, b) {
    final byXp = b.xp.compareTo(a.xp);
    if (byXp != 0) return byXp;
    return b.readingMinutes.compareTo(a.readingMinutes);
  });
  return entries;
}

abstract interface class CommunityRepository {
  Future<CommunityState> load();

  Future<CommunityState> updateProfile({
    String? displayName,
    String? handle,
    String? bio,
    bool? signedIn,
    int? avatarSeed,
  });

  Future<CommunityState> setRole(
    CommunityRole role, {
    bool adminOverride = false,
  });

  Future<CommunityState> claimDailyCheckIn(int todayDayNumber);

  Future<CommunityState> unlockFeature(FeatureStoreItem item);

  Future<CommunityState> donateSpiritStones({
    required String tierId,
    required String badgeTitle,
    required int stones,
  });

  Future<CommunityState> publishStory({
    required String title,
    required String genre,
    required String synopsis,
    required String body,
  });

  Future<CommunityState> toggleStoryLike(String storyId);

  Future<CommunityState> submitCharacterArt({
    required String characterName,
    required String novelTitle,
    required String styleTag,
    required String caption,
    required int accentHex,
    String imageUrl = '',
  });

  Future<CommunityState> toggleArtLike(String artId);

  Future<CommunityState> submitDeveloperPackage({
    required String packageId,
    required String name,
    required String version,
    required int abiVersion,
    required String sha256,
    required String notes,
  });

  Future<CommunityState> moderateStory({
    required String storyId,
    required ModerationStatus status,
    String note = '',
  });

  Future<CommunityState> moderateArt({
    required String artId,
    required ModerationStatus status,
    String note = '',
  });

  Future<CommunityState> moderateSubmission({
    required String submissionId,
    required ModerationStatus status,
    String note = '',
  });

  Future<CommunityState> adminGrantEntitlement({
    required String featureId,
    required bool grant,
  });
}
