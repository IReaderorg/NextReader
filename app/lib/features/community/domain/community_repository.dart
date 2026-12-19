import 'community_models.dart';

/// Thrown when Supabase is unconfigured, the user is unauthenticated, a
/// server-enforced permission check fails, or a remote request fails.
final class CommunityBackendException implements Exception {
  const CommunityBackendException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Pure-Dart input validators matching IReader's Supabase SQL constraints.
final class CommunityValidators {
  const CommunityValidators._();

  static String? validateEmail(String raw) {
    final trimmed = raw.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(trimmed)) {
      return 'Enter a valid email address.';
    }
    return null;
  }

  static String? validatePassword(String raw) {
    if (raw.length < 6) {
      return 'Password must be at least 6 characters.';
    }
    return null;
  }

  static String? validateUsername(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty && trimmed.length < 3) {
      return 'Username must be at least 3 characters (Supabase constraint).';
    }
    return null;
  }

  static String? validateEthWallet(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!RegExp(r'^0x[a-fA-F0-9]{40}$').hasMatch(trimmed)) {
      return 'Ethereum wallet address must match 0x followed by 40 hex characters.';
    }
    return null;
  }

  static String? validateHttpsUrl(String raw, {required bool requiredField}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return requiredField ? 'Enter a valid HTTPS URL.' : null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return 'Enter a valid HTTPS URL.';
    }
    return null;
  }

  static String? validatePluginSubmission({
    required String pluginId,
    required String name,
    required String version,
  }) {
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{2,63}$').hasMatch(pluginId.trim())) {
      return 'Plugin ID must be 3–64 lowercase letters, digits, dots, underscores, or hyphens.';
    }
    if (name.trim().length < 2) {
      return 'Enter a plugin name (at least 2 characters).';
    }
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version.trim())) {
      return 'Use semantic versioning (e.g. 1.0.0).';
    }
    return null;
  }
}

/// Real remote community & Supabase backend contract (zero local demo seeding).
abstract interface class CommunityRepository {
  // ---- Hub & Auth ----

  Future<CommunityHubSnapshot> loadHubOverview();

  Future<CloudProfile?> getCurrentProfile({bool forceRefresh = false});

  Future<CloudProfile> signIn({
    required String email,
    required String password,
  });

  Future<CloudProfile?> signUp({
    required String email,
    required String password,
    String username = '',
  });

  Future<void> signOut();

  Future<void> sendPasswordReset(String email);

  Future<CloudProfile> updateProfile({
    String? username,
    String? displayName,
    String? bio,
    String? ethWalletAddress,
  });

  // ---- Online Leaderboards ----

  Future<List<LeaderboardEntry>> fetchReadingLeaderboard({
    int limit = 50,
    int offset = 0,
  });

  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  });

  Future<void> syncReadingStats({
    required int totalMinutes,
    required int totalChapters,
    required int booksCompleted,
    required int currentStreak,
    required int longestStreak,
  });

  // ---- Community Stories (community_books & community_chapters) ----

  Future<List<CommunityBookItem>> fetchCommunityBooks({
    String? query,
    int limit = 50,
  });

  Future<List<CommunityChapterItem>> fetchCommunityChapters(String bookId);

  Future<String> fetchCommunityChapterContent(String chapterId);

  Future<CommunityBookItem> publishCommunityBook({
    required String title,
    required String author,
    required String description,
    required List<String> genres,
    required String chapterTitle,
    required String chapterContent,
    String language = 'en',
  });

  Future<void> rateCommunityChapter({
    required String chapterId,
    required int rating,
  });

  // ---- Character Art Gallery (character_art & character_art_likes) ----

  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({int limit = 50});

  Future<CharacterArtItem> submitCharacterArt({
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

  // ---- Feature Store (Real IReader Plugin Repo) & Badges & Spirit Stones ----

  Future<List<FeaturePluginItem>> fetchOfficialPlugins();

  Future<List<BadgeCatalogItem>> fetchAvailableBadges();

  Future<List<SpiritStoneTransaction>> fetchSpiritStoneTransactions({
    int limit = 50,
  });

  Future<DailyCheckinResult> claimDailyCheckIn();

  Future<int> spendSpiritStones({
    required String itemType,
    required String itemId,
    required int cost,
  });

  Future<void> submitPaymentProof({
    required String badgeId,
    required String transactionId,
    required String paymentMethod,
    String proofImageUrl = '',
  });

  // ---- Developer Portal (developer_plugins) ----

  Future<List<DeveloperPluginItem>> fetchDeveloperPlugins();

  Future<DeveloperPluginItem> registerDeveloperPlugin({
    required String pluginId,
    required String pluginName,
    required String pluginVersion,
    required String description,
    String monetizationType = 'FREE',
  });

  // ---- Admin Tools (server-verified is_user_admin) ----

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

  // ---- Book & Chapter Reviews (book_reviews & chapter_reviews) ----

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

  // ---- Global & Community Glossaries (glossary_entries & community_glossaries) ----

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

  // ---- Achievements (achievement_definitions, user_achievements, evaluate_achievements) ----

  Future<List<RemoteAchievementItem>> fetchAchievements();

  Future<List<RemoteAchievementItem>> evaluateAchievements();

  /// Clears any cached session/profile state when Supabase configuration changes.
  void invalidateCache();
}
