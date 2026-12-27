import 'dart:typed_data';

import 'community_models.dart';

/// Stable, localized failure categories. Private provider payloads never
/// enter diagnostic text or view state.
final class CommunityBackendException implements Exception {
  const CommunityBackendException(this.issue, {required this.operation});
  final CommunityIssue issue;
  final String operation;
}

typedef PublicReviewDraft = ({
  String bookTitle,
  String? chapterName,
  int rating,
  String reviewText,
});

typedef CommunityReviewApproval = ({
  String account,
  String destination,
  String approval,
});

abstract interface class ReviewedPublications {
  /// A missing approval leaves the draft unpublished.
  Future<CommunityReviewApproval?> reviewPublication(PublicReviewDraft draft);

  Future<RemoteBookReviewItem> publishBookReview(
    PublicReviewDraft draft,
    String approval,
  );

  Future<RemoteChapterReviewItem> publishChapterReview(
    PublicReviewDraft draft,
    String approval,
  );
}

/// Local IDs and the enabled flag identify the entries for review only.
typedef GlossaryUploadTerm = ({
  String id,
  bool enabled,
  String bookKey,
  String bookTitle,
  String sourceTerm,
  String targetTerm,
  String termType,
  String notes,
});

typedef GlossaryUploadReview = ({
  String account,
  String approval,
  List<GlossaryUploadTerm> terms,
});

abstract interface class ReviewedGlossarySync {
  /// No network request. Null only when the current host lacks reviewed sync.
  Future<GlossaryUploadReview?> reviewReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  });

  Future<int> uploadReviewedGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
    required String approval,
    required List<String> selected,
  });
}

typedef DiscordTarget = ({int revision, String url, bool proxy});

typedef ArtworkReceipt = ({
  String character,
  String title,
  String author,
  String description,
  String model,
});

abstract interface class DiscordSharing {
  /// In-memory display receipts only. No images, prompts, keys or webhooks.
  List<ArtworkReceipt> recentArtwork(int? session);

  Future<DiscordTarget> discordDestination();
  Future<Uint8List?> pickArtwork();
  Future<bool> saveArtwork(Uint8List bytes);
  Future<void> postToDiscord({
    required DiscordTarget destination,
    required String kind,
    required Uint8List image,
    required String title,
    required String author,
    required String text,
    required String character,
    required String model,
    required String prompt,
  });
}

abstract interface class AccountPassword {
  Future<void> changePassword({
    required String profileId,
    required String currentPassword,
    required String newPassword,
  });
}

abstract interface class CharacterArtDetails {
  Future<List<CharacterArtItem>> artForBook(
    String bookTitle, {
    required bool approved,
  });
  Future<Uint8List> artDetail(
    String artId,
    String approvedUrl, {
    required bool approved,
  });
  Future<void> reportArt(String artId, String reason, {required bool approved});
}

abstract interface class ProfileStanding {
  Future<DonationLeaderboardEntry?> ownDonation(String profileId);
  Future<LeaderboardEntry?> ownRank(String profileId);
  Future<int?> discordOnline();
}

abstract interface class ProfileActivity {
  Future<ProfileSummary> localSummary(CloudProfile profile, int today);
  Future<ProfileSocial> social(String profileId);
  Future<Uint8List> avatar(
    String profileId,
    String url, {
    required bool approved,
  });
  Future<Uint8List> cover(
    String profileId,
    String url, {
    required bool approved,
  });
  Future<void> postComment(
    String profileId,
    String text, {
    required bool approved,
  });
}

abstract interface class ReadingSpeedSharing {
  /// Requires a reading_stats_speed review and both consent choices.
  Future<void> syncReadingStatsWithSpeed({
    required int today,
    required bool approved,
    required bool speedApproved,
    required String approval,
  });
}

/// Operations available to community screens, reviews and glossaries.
typedef CommunityAuthTarget = ({int revision, String url});

abstract interface class CommunityRepository {
  Future<CommunityHubSnapshot> loadHubOverview();

  Future<CloudProfile?> getCurrentProfile({bool forceRefresh = false});

  Future<CloudProfile> signIn({
    required CommunityAuthTarget target,
    required String email,
    required String password,
  });

  Future<CloudProfile?> signUp({
    required CommunityAuthTarget target,
    required String email,
    required String password,
    String username = '',
  });

  Future<void> signOut();

  Future<void> sendPasswordReset(
    String email, {
    required CommunityAuthTarget target,
  });

  Future<CloudProfile> updateProfile({
    String? username,
    String? displayName,
    String? bio,
    String? ethWalletAddress,
    String? avatarUrl,
    String? coverUrl,
    String? expectedProfileId,
  });

  Future<List<LeaderboardEntry>> fetchReadingLeaderboard({
    int limit = 50,
    int offset = 0,
  });

  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  });

  /// Existing callers may decline without a review. Sharing requires one.
  Future<void> syncReadingStats({
    required int today,
    required bool approved,
    String approval = '',
  });

  Future<List<CommunityBookItem>> fetchCommunityBooks({
    String? query,
    int limit = 50,
  });

  Future<List<CommunityChapterItem>> fetchCommunityChapters(String bookId);

  Future<String> fetchCommunityChapterContent(String chapterId);

  Future<CommunityReviewApproval?> reviewSubmission(String kind);

  Future<CommunityBookItem> publishCommunityBook({
    required String approval,
    required String title,
    required String author,
    required String description,
    required String genres,
    required String chapterTitle,
    required String chapterContent,
    String language = 'en',
  });

  Future<void> rateCommunityChapter({
    required String chapterId,
    required int rating,
  });

  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({int limit = 50});

  Future<Uint8List> artwork(String artId);

  Future<CharacterArtItem> submitCharacterArt({
    required String approval,
    required String characterName,
    required String bookTitle,
    required String imageUrl,
    String bookAuthor = '',
    String description = '',
    String aiModel = '',
    String prompt = '',
    List<String> tags = const [],
  });

  Future<bool> toggleCharacterArtLike(String artId);

  Future<List<FeaturePluginItem>> fetchOfficialPlugins();

  Future<List<BadgeCatalogItem>> fetchAvailableBadges();

  Future<List<SpiritStoneTransaction>> fetchSpiritStoneTransactions({
    int limit = 50,
  });

  Future<DailyCheckinResult> claimDailyCheckIn({required String approval});

  Future<int> redeemBadge({
    required String approval,
    required String badgeId,
    required int cost,
  });

  Future<void> submitPaymentProof({
    required String approval,
    required String badgeId,
    required String transactionId,
    required String paymentMethod,
    String proofImageUrl = '',
  });

  Future<List<DeveloperPluginItem>> fetchDeveloperPlugins();

  Future<DeveloperPluginItem> registerDeveloperPlugin({
    required String pluginId,
    required String pluginName,
    required String pluginVersion,
    required String description,
    String monetizationType = 'FREE',
  });

  Future<List<PaymentProofItem>> fetchPendingPaymentProofs();

  Future<void> reviewPaymentProof({
    required String proofId,
    required ModerationStatus decision,
  });

  Future<List<CharacterArtItem>> fetchPendingCharacterArt();

  Future<void> reviewCharacterArt({
    required String artId,
    required ModerationStatus decision,
    String rejectionReason = '',
  });

  Future<List<AdminUserItem>> fetchAdminUsers({String? search, int limit = 50});

  Future<void> adminAssignBadge({
    required String userId,
    required String badgeId,
  });

  Future<void> postAnnouncement({
    required String title,
    required String body,
    String discordUrl = '',
  });

  Future<List<RemoteBookReviewItem>> fetchBookReviews(String bookTitle);

  Future<RemoteBookReviewItem> submitBookReview({
    required String bookTitle,
    required int rating,
    required String reviewText,
  });

  Future<List<RemoteChapterReviewItem>> fetchChapterReviews(String bookTitle);

  Future<RemoteChapterReviewItem> submitChapterReview({
    required String bookTitle,
    required String chapterName,
    required int rating,
    required String reviewText,
  });

  Future<List<RemoteGlossaryEntry>> fetchCommunityGlossaries({String? bookKey});

  Future<List<RemoteGlossaryEntry>> fetchMyGlossaries();

  Future<void> syncGlossaryEntry({
    required String bookKey,
    required String bookTitle,
    required String sourceTerm,
    required String targetTerm,
    String termType = 'custom',
    String notes = '',
    bool isPublic = false,
  });

  /// Upload the saved private glossary only for the approved project and revisions.
  Future<int> syncReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  });

  Future<List<RemoteAchievementItem>> fetchAchievements();

  Future<List<RemoteAchievementItem>> evaluateAchievements({
    required String approval,
  });

  /// Discard any view requests started before a project change.
  void invalidateCache();
}

typedef OwnedTitle = ({String id, String name, String rarity, bool active});
typedef TitleShelf = ({
  List<OwnedTitle> owned,
  bool purchaseEnabled,
  String scope,
});

/// A write uses the opaque account and ownership scope from the displayed shelf.
abstract interface class TitleRepository {
  Future<TitleShelf> fetchTitles();
  Future<void> equipTitle({required String scope, String? titleId});
  Future<int> purchaseTitle({
    required String scope,
    required String titleId,
    required int cost,
  });
}
