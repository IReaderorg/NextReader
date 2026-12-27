import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../storage/sync_config_fixture.dart';

const reader = CloudProfile(
  id: 'reader',
  username: 'reader',
  email: 'reader@example.org',
  effectiveName: 'Reader One',
  spiritStones: 9,
);

const moderator = CloudProfile(
  id: 'admin',
  email: 'admin@example.org',
  username: 'admin',
  effectiveName: 'Moderator',
  isAdmin: true,
  hasDeveloperAccess: true,
);

const plugin = FeaturePluginItem(
  id: 'catalog-item',
  name: 'Voice pack',
  version: '2.0.0',
  versionCode: 4,
  description: 'Catalog description',
  authorName: 'Project',
  kind: 'TTS',
  downloadUrl: 'https://example.org/package',
  filterType: 'TTS',
  isFree: true,
);

const badge = BadgeCatalogItem(
  id: 'blue',
  name: 'Blue',
  description: 'Badge description',
  icon: '',
  category: 'Avatar',
  rarity: 'Rare',
  kind: 'PURCHASABLE',
  isCosmetic: true,
  isPurchasable: true,
  costSpiritStones: 2,
);

const art = CharacterArtItem(
  id: 'approved',
  characterName: 'Astrid',
  bookTitle: 'Night novel',
  imageUrl: 'https://example.org/thumbnail',
);

const ranking = LeaderboardEntry(
  userId: 'reader',
  username: 'Reader One',
  totalReadingTimeMinutes: 8,
  totalChaptersRead: 1,
  booksCompleted: 0,
  readingStreak: 1,
  rank: 1,
  isCurrentUser: true,
);

const firstBook = CommunityBookItem(id: 'first', title: 'Night novel');

/// Typed UI responses. Protocol and account isolation run against Rust fixtures.
class CommunityFixture extends Fake implements CommunityRepository {
  CloudProfile? profile;
  CommunityHubSnapshot? hub;
  List<FeaturePluginItem> plugins = const [];
  List<BadgeCatalogItem> badges = const [];
  List<CommunityBookItem> books = const [];
  List<CharacterArtItem> gallery = const [];
  List<PaymentProofItem> proofs = const [];
  List<LeaderboardEntry> rankingRows = const [];
  Completer<List<LeaderboardEntry>>? pendingRanking;
  Completer<List<CommunityBookItem>>? pendingBooks;
  Completer<DailyCheckinResult>? pendingClaim;
  Completer<void>? pendingReset;
  final authTargets = <CommunityAuthTarget>[];
  Completer<CommunityReviewApproval?>? pendingSubmission;
  SyncConfigFixture reviewSettings = SyncConfigFixture.connected();
  Object? rankingProblem;
  CommunityIssue? loginProblem;
  CommunityIssue? storyProblem;
  CommunityIssue? moderationProblem;
  CommunityIssue? rightsProblem;
  int invalidations = 0;
  int rankingRequests = 0;
  int signOuts = 0;
  int adminReads = 0;
  int developerReads = 0;
  int dailyClaims = 0;
  final artworkIds = <String>[];
  final approvalRequests = <(int, bool)>[];
  final spends = <(String, int)>[];
  final submissionReviews = <String>[];
  final submissionTokens = <(String, String)>[];
  final signs = <(String, String)>[];
  final stories = <(String, String, String)>[];
  final moderation = <(String, ModerationStatus)>[];
  final announcements = <(String, String)>[];
  final registrations = <(String, String)>[];

  @override
  Future<void> postAnnouncement({
    required String title,
    required String body,
    String discordUrl = '',
  }) async {
    announcements.add((title, body));
  }

  @override
  Future<DeveloperPluginItem> registerDeveloperPlugin({
    required String pluginId,
    required String pluginName,
    required String pluginVersion,
    required String description,
    String monetizationType = 'FREE',
  }) async {
    registrations.add((pluginId, pluginName));
    return DeveloperPluginItem(
      id: 'release',
      developerId: moderator.id,
      pluginId: pluginId,
      pluginName: pluginName,
      pluginVersion: pluginVersion,
    );
  }

  @override
  void invalidateCache() {
    invalidations++;
  }

  @override
  Future<CommunityHubSnapshot> loadHubOverview() async =>
      hub ??
      CommunityHubSnapshot(
        supabaseConfigured: profile != null,
        supabaseUrl: '',
        profile: profile,
      );

  @override
  Future<CloudProfile?> getCurrentProfile({bool forceRefresh = false}) async {
    if (rightsProblem case final issue?) {
      throw CommunityBackendException(issue, operation: 'profile');
    }
    return profile;
  }

  @override
  Future<CloudProfile> signIn({
    required CommunityAuthTarget target,
    required String email,
    required String password,
  }) async {
    authTargets.add(target);
    signs.add((email, password));
    if (loginProblem case final issue?) {
      throw CommunityBackendException(issue, operation: 'sign_in');
    }
    return profile = reader;
  }

  @override
  Future<void> sendPasswordReset(
    String email, {
    required CommunityAuthTarget target,
  }) async {
    authTargets.add(target);
    if (pendingReset case final pending?) await pending.future;
  }

  @override
  Future<void> signOut() async {
    signOuts++;
    profile = null;
  }

  @override
  Future<List<RemoteAchievementItem>> fetchAchievements() async => const [];

  @override
  Future<List<FeaturePluginItem>> fetchOfficialPlugins() async => plugins;

  @override
  Future<List<BadgeCatalogItem>> fetchAvailableBadges() async => badges;

  @override
  Future<CommunityReviewApproval?> reviewSubmission(String kind) async {
    submissionReviews.add(kind);
    if (pendingSubmission != null) return pendingSubmission!.future;
    if (kind == 'reading_stats' ||
        kind == 'reading_stats_speed' ||
        kind == 'achievements') {
      final owner = profile;
      final destination = reviewSettings.state.authUrl;
      if (owner == null || destination == null) return null;
      return (
        account: owner.email.isEmpty ? owner.id : owner.email,
        destination: destination,
        approval: 'opaque-$kind-${submissionReviews.length}',
      );
    }
    return (
      account: reader.email,
      destination: 'https://project.example.org',
      approval: 'opaque-$kind-${submissionReviews.length}',
    );
  }

  @override
  Future<int> redeemBadge({
    required String approval,
    required String badgeId,
    required int cost,
  }) async {
    submissionTokens.add(('badge', approval));
    spends.add((badgeId, cost));
    return 7;
  }

  @override
  Future<void> submitPaymentProof({
    required String approval,
    required String badgeId,
    required String transactionId,
    required String paymentMethod,
    String proofImageUrl = '',
  }) async {
    submissionTokens.add(('proof', approval));
  }

  @override
  Future<List<SpiritStoneTransaction>> fetchSpiritStoneTransactions({
    int limit = 50,
  }) async => const [];

  @override
  Future<DailyCheckinResult> claimDailyCheckIn({
    required String approval,
  }) async {
    submissionTokens.add(('check_in', approval));
    dailyClaims++;
    if (pendingClaim != null) return pendingClaim!.future;
    return const DailyCheckinResult(
      alreadyClaimed: false,
      streakDay: 1,
      reward: 1,
    );
  }

  @override
  Future<List<DeveloperPluginItem>> fetchDeveloperPlugins() async {
    developerReads++;
    return const [];
  }

  @override
  Future<List<PaymentProofItem>> fetchPendingPaymentProofs() async {
    adminReads++;
    return proofs;
  }

  @override
  Future<void> reviewPaymentProof({
    required String proofId,
    required ModerationStatus decision,
  }) async {
    moderation.add((proofId, decision));
    if (moderationProblem case final issue?) {
      throw CommunityBackendException(issue, operation: 'review_proof');
    }
    proofs = const [];
  }

  @override
  Future<List<CharacterArtItem>> fetchPendingCharacterArt() async => const [];

  @override
  Future<List<AdminUserItem>> fetchAdminUsers({
    String? search,
    int limit = 50,
  }) async => const [];

  @override
  Future<List<LeaderboardEntry>> fetchReadingLeaderboard({
    int limit = 50,
    int offset = 0,
  }) async {
    rankingRequests++;
    if (rankingProblem case final issue?) throw issue;
    if (pendingRanking case final pending?) return pending.future;
    return rankingRows;
  }

  @override
  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  }) async => const [];

  @override
  Future<void> syncReadingStats({
    required int today,
    required bool approved,
    String approval = '',
  }) async {
    submissionTokens.add(('reading_stats', approval));
    approvalRequests.add((today, approved));
  }

  @override
  Future<List<CommunityBookItem>> fetchCommunityBooks({
    String? query,
    int limit = 50,
  }) async {
    if (query == 'old' && pendingBooks != null) return pendingBooks!.future;
    return books;
  }

  @override
  Future<CommunityBookItem> publishCommunityBook({
    required String approval,
    required String title,
    required String author,
    required String description,
    required String genres,
    required String chapterTitle,
    required String chapterContent,
    String language = 'en',
  }) async {
    submissionTokens.add(('story', approval));
    stories.add((title, genres, chapterContent));
    if (storyProblem case final issue?) {
      throw CommunityBackendException(issue, operation: 'publish_book');
    }
    books = [firstBook];
    return firstBook;
  }

  @override
  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({
    int limit = 50,
  }) async => gallery;

  @override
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
  }) async {
    submissionTokens.add(('art', approval));
    return art;
  }

  @override
  Future<Uint8List> artwork(String artId) async {
    artworkIds.add(artId);
    throw const CommunityBackendException(
      CommunityIssue.unavailable,
      operation: 'artwork',
    );
  }
}

Future<AppStrings> mountCommunity(
  WidgetTester tester,
  CommunityFixture fixture,
  Widget page, {
  String locale = 'es',
  double scale = 1,
  bool dark = false,
  SyncConfigFixture? config,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final settings = config ?? SyncConfigFixture.connected();
  fixture.reviewSettings = settings;
  await tester.pumpWidget(
    AppServicesScope(
      services: AppServices.create(syncConfig: settings, community: fixture),
      child: MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: page,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(page.runtimeType)).l10n;
}

Future<void> pressCommunity(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder communityField(String key) => find.byKey(ValueKey(key));
