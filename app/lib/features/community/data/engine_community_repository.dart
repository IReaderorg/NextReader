import 'dart:async';
import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart';
import '../../../shared/data/bounded_bytes.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../platform/engine_vault.dart' show prepareCloudAccess;
import '../../storage/domain/sync_config.dart';
import '../domain/community_models.dart';
import '../domain/community_repository.dart';

part 'community_mapping.dart';

enum _Access { public, optional, account }

/// Only typed requests and display values cross the native/web boundary.
/// Rust owns sessions, project routing, validation and remote operations.
final class EngineCommunityRepository
    implements
        CommunityRepository,
        ReviewedPublications,
        ReviewedGlossarySync,
        ProfileStanding,
        AccountPassword,
        TitleRepository,
        DiscordSharing,
        ReadingSpeedSharing,
        ProfileActivity,
        CharacterArtDetails {
  EngineCommunityRepository({
    String? database,
    required this._settings,
    this.onStatsSynced,
  }) : _database = EngineDatabase(database);

  final EngineDatabase _database;
  final SyncConfigStore _settings;
  final void Function()? onStatsSynced;
  Future<void>? _ready;
  Future<void>? _silentSync;
  DateTime? _lastSilentSync;
  static const _silentSyncCooldown = Duration(minutes: 3);
  int _generation = 0;
  int? _artSession;
  final _recentArtwork = <ArtworkReceipt>[];

  @override
  List<ArtworkReceipt> recentArtwork(int? session) {
    if (_artSession != session) {
      _artSession = session;
      _recentArtwork.clear();
    }
    return _recentArtwork;
  }

  @override
  void invalidateCache() {
    _recentArtwork.clear();
    _generation++;
  }

  Future<void> _ensureSettings() async {
    final pending = _ready ??= _settings.load().then<void>((_) {});
    try {
      await pending;
    } catch (_) {
      if (identical(_ready, pending)) _ready = null;
      rethrow;
    }
  }

  Future<T> _run<T>(
    String action,
    Future<T> Function(String db) operation, {
    _Access access = _Access.account,
    bool changesAccount = false,
  }) async {
    if (changesAccount) invalidateCache();
    final generation = _generation;
    void checkCurrent() {
      if (generation != _generation) {
        throw CommunityBackendException(
          CommunityIssue.stale,
          operation: action,
        );
      }
    }

    try {
      await _ensureSettings();
      checkCurrent();
      final db = await _database.path;
      if (access != _Access.public) {
        try {
          await prepareCloudAccess(db);
        } catch (_, stack) {
          if (access == _Access.account) {
            Error.throwWithStackTrace(
              CommunityBackendException(
                CommunityIssue.storage,
                operation: action,
              ),
              stack,
            );
          }
          // A locked vault still permits anonymous catalog and public reads.
        }
      }
      checkCurrent();
      final result = await operation(db);
      checkCurrent();
      return result;
    } on CommunityBackendException {
      rethrow;
    } catch (error, stack) {
      final issue = error is SyncConfigFailure
          ? switch (error.issue) {
              SyncConfigIssue.invalid ||
              SyncConfigIssue.review => CommunityIssue.review,
              SyncConfigIssue.unconfigured => CommunityIssue.unconfigured,
              SyncConfigIssue.stale => CommunityIssue.stale,
              SyncConfigIssue.storage => CommunityIssue.storage,
            }
          : _issue(error.toString());
      Error.throwWithStackTrace(
        CommunityBackendException(issue, operation: action),
        stack,
      );
    }
  }

  @override
  Future<ProfileSummary> localSummary(CloudProfile profile, int today) =>
      _run('profile_summary', (db) async {
        final result = await api.communityProfileSummary(
          db: db,
          today: today,
          accountLevel: profile.level,
          accountXp: profile.xp,
        );
        return (
          hours: result.hours,
          books: result.books,
          chapters: result.chapters,
          streak: result.streak,
          level: result.level,
          xp: result.xp,
          progress: result.progress,
        );
      }, access: _Access.public);

  @override
  Future<DonationLeaderboardEntry?> ownDonation(String profileId) =>
      _run('own_donation', (db) async {
        final result = await api.communityOwnDonation(
          db: db,
          profileId: profileId,
        );
        return result == null ? null : _donationLeaderboardEntry(result);
      });

  @override
  Future<LeaderboardEntry?> ownRank(String profileId) =>
      _run('own_rank', (db) async {
        final result = await api.communityOwnRank(db: db, profileId: profileId);
        if (result == null) return null;
        onStatsSynced?.call();
        return _leaderboardEntry(result);
      });

  @override
  Future<int?> discordOnline() => _run(
    'discord_online',
    (db) => api.communityDiscordOnline(db: db),
    access: _Access.public,
  );

  @override
  Future<ProfileSocial> social(String profileId) =>
      _run('profile_social', (db) async {
        final result = await api.communityProfileSocial(
          db: db,
          profileId: profileId,
        );
        return (
          followers: result.followers,
          following: result.following,
          recentActivity: result.recentActivity
              ?.map<ProfileActivityItem>(
                (item) => (
                  id: item.id,
                  activityType: item.activityType,
                  bookId: item.bookId,
                  bookTitle: item.bookTitle,
                  chapterNumber: item.chapterNumber,
                  description: item.description,
                  createdAt: item.createdAt,
                ),
              )
              .toList(growable: false),
          comments: result.comments
              ?.map<ProfileComment>(
                (item) => (
                  author: item.author,
                  own: item.own,
                  text: item.text,
                  likes: item.likes,
                  createdAt: item.createdAt,
                ),
              )
              .toList(growable: false),
        );
      });

  @override
  Future<Uint8List> avatar(
    String profileId,
    String url, {
    required bool approved,
  }) => _run(
    'profile_avatar',
    (db) => api.communityProfileAvatar(
      db: db,
      profileId: profileId,
      url: url,
      approved: approved,
    ),
  );

  @override
  Future<Uint8List> cover(
    String profileId,
    String url, {
    required bool approved,
  }) => _run(
    'profile_cover',
    (db) => api.communityProfileCover(
      db: db,
      profileId: profileId,
      url: url,
      approved: approved,
    ),
  );

  @override
  Future<void> postComment(
    String profileId,
    String text, {
    required bool approved,
  }) => _run(
    'post_profile_comment',
    (db) => api.communityPostProfileComment(
      db: db,
      profileId: profileId,
      text: text,
      approved: approved,
    ),
  );

  @override
  Future<DiscordTarget> discordDestination() => _run('discord_destination', (
    db,
  ) async {
    final target = await api.communityDiscordDestination(db: db);
    return (url: target.url, revision: target.revision, proxy: target.proxy);
  }, access: _Access.public);

  @override
  Future<Uint8List?> pickArtwork() => _run('pick_artwork', (_) async {
    final stream = await pickReaderBackdropStream(artwork: true);
    if (stream == null) return null;
    final image = await readBoundedBytes(
      stream,
      maxBytes: 4 * 1024 * 1024,
      overflow: const CommunityBackendException(
        CommunityIssue.tooLarge,
        operation: 'pick_artwork',
      ),
    );
    return api.communityDiscordImage(image: image);
  }, access: _Access.public);

  @override
  Future<bool> saveArtwork(Uint8List bytes) =>
      const DocumentSaver().artwork(bytes);

  @override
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
  }) => _run(
    'discord_post',
    (db) => api.communityDiscordPost(
      db: db,
      image: image,
      post: wire.DiscordPost(
        destination: wire.DiscordDestination(
          url: destination.url,
          revision: destination.revision,
          proxy: destination.proxy,
        ),
        approved: true,
        kind: kind,
        title: title,
        author: author,
        text: text,
        character: character,
        model: model,
        prompt: prompt,
      ),
    ),
    access: _Access.public,
  );

  @override
  Future<CommunityHubSnapshot> loadHubOverview() => _run(
    'hub',
    (db) async => _communityHubSnapshot(await api.communityHub(db: db)),
    access: _Access.optional,
  );

  @override
  Future<CloudProfile?> getCurrentProfile({bool forceRefresh = false}) =>
      _run('profile', (db) async {
        final profile = await api.communityProfile(
          db: db,
          forceRefresh: forceRefresh,
        );
        if (profile == null) return null;
        onStatsSynced?.call();
        return _cloudProfile(profile);
      });

  @override
  Future<CloudProfile> signIn({
    required CommunityAuthTarget target,
    required String email,
    required String password,
  }) async {
    final profile = await _login(target, email, password, signup: false);
    if (profile == null) {
      throw const CommunityBackendException(
        CommunityIssue.invalidResponse,
        operation: 'sign_in',
      );
    }
    return profile;
  }

  @override
  Future<CloudProfile?> signUp({
    required CommunityAuthTarget target,
    required String email,
    required String password,
    String username = '',
  }) => _login(target, email, password, signup: true, username: username);

  Future<CloudProfile?> _login(
    CommunityAuthTarget target,
    String email,
    String password, {
    required bool signup,
    String username = '',
  }) => _run(signup ? 'sign_up' : 'sign_in', (db) async {
    final profile = await api.communityLoginAt(
      db: db,
      revision: target.revision,
      approvedUrl: target.url,
      signup: signup,
      input: wire.CommunityLogin(
        email: email,
        password: password,
        username: username,
      ),
    );
    if (profile == null) return null;
    onStatsSynced?.call();
    unawaited(syncReadingStatsSilently(force: true));
    return _cloudProfile(profile);
  }, changesAccount: true);

  @override
  Future<void> signOut() => _run(
    'sign_out',
    (db) => api.communitySignOut(db: db),
    changesAccount: true,
  );

  @override
  Future<void> changePassword({
    required String profileId,
    required String currentPassword,
    required String newPassword,
  }) => _run(
    'change_password',
    (db) => api.communityChangePassword(
      db: db,
      profileId: profileId,
      currentPassword: currentPassword,
      newPassword: newPassword,
    ),
    changesAccount: true,
  );

  @override
  Future<void> sendPasswordReset(
    String email, {
    required CommunityAuthTarget target,
  }) => _run(
    'reset_password',
    (db) => api.communityResetPasswordAt(
      db: db,
      email: email,
      revision: target.revision,
      approvedUrl: target.url,
    ),
    access: _Access.public,
  );

  @override
  Future<CloudProfile> updateProfile({
    String? username,
    String? displayName,
    String? bio,
    String? ethWalletAddress,
    String? avatarUrl,
    String? coverUrl,
    String? expectedProfileId,
  }) => _run(
    'update_profile',
    (db) async => _cloudProfile(
      await api.communityUpdateProfile(
        db: db,
        input: wire.CommunityProfilePatch(
          username: username,
          displayName: displayName,
          bio: bio,
          ethWalletAddress: ethWalletAddress,
          avatarUrl: avatarUrl,
          coverUrl: coverUrl,
          expectedProfileId: expectedProfileId,
        ),
      ),
    ),
  );

  @override
  Future<List<LeaderboardEntry>> fetchReadingLeaderboard({
    int limit = 50,
    int offset = 0,
  }) => _run(
    'reading_leaderboard',
    (db) async {
      final rows = List<LeaderboardEntry>.unmodifiable(
        (await api.communityReadingLeaderboard(
          db: db,
          limit: limit,
          offset: offset,
        )).map(_leaderboardEntry),
      );
      if (rows.any((entry) => entry.isCurrentUser)) {
        onStatsSynced?.call();
      }
      return rows;
    },
    access: _Access.optional,
  );

  @override
  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  }) => _run(
    'donation_leaderboard',
    (db) async => List<DonationLeaderboardEntry>.unmodifiable(
      (await api.communityDonationLeaderboard(
        db: db,
        limit: limit,
        offset: offset,
      )).map(_donationLeaderboardEntry),
    ),
    access: _Access.optional,
  );

  @override
  Future<void> syncReadingStats({
    required int today,
    required bool approved,
    String approval = '',
  }) => _run('sync_reviewed_reading_stats', (db) async {
    await api.communitySyncReviewedReadingStats(
      db: db,
      today: today,
      approved: approved,
      speedApproved: false,
      approval: approval,
    );
    onStatsSynced?.call();
  });

  @override
  Future<void> syncReadingStatsWithSpeed({
    required int today,
    required bool approved,
    required bool speedApproved,
    required String approval,
  }) => _run('sync_reviewed_reading_stats', (db) async {
    await api.communitySyncReviewedReadingStats(
      db: db,
      today: today,
      approved: approved && speedApproved,
      speedApproved: speedApproved,
      approval: approval,
    );
    onStatsSynced?.call();
  });

  /// Monotonic, best-effort background sync triggered on sign-in and periodic
  /// reader session exits so Omnira and IReader reading totals stay aligned.
  Future<void> syncReadingStatsSilently({bool force = false}) {
    final active = _silentSync;
    if (active != null) return active;
    final now = DateTime.now();
    if (!force &&
        _lastSilentSync != null &&
        now.difference(_lastSilentSync!) < _silentSyncCooldown) {
      return Future<void>.value();
    }
    _lastSilentSync = now;
    final today =
        DateTime.utc(now.year, now.month, now.day).millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
    final task = () async {
      try {
        await _run(
          'sync_reading_stats_auto',
          (db) => api.communitySyncReadingStats(
            db: db,
            today: today,
            approved: true,
          ),
        );
        onStatsSynced?.call();
      } catch (_) {
        // Signed out, unconfigured, locked vault, or offline: ignore silently.
      } finally {
        _silentSync = null;
      }
    }();
    _silentSync = task;
    return task;
  }

  @override
  Future<List<CommunityBookItem>> fetchCommunityBooks({
    String? query,
    int limit = 50,
  }) => _run(
    'books',
    (db) async => List<CommunityBookItem>.unmodifiable(
      (await api.communityBooks(
        db: db,
        query: query,
        limit: limit,
      )).map(_communityBookItem),
    ),
    access: _Access.optional,
  );

  @override
  Future<List<CommunityChapterItem>> fetchCommunityChapters(String bookId) =>
      _run(
        'chapters',
        (db) async => List<CommunityChapterItem>.unmodifiable(
          (await api.communityChapters(
            db: db,
            bookId: bookId,
          )).map(_communityChapterItem),
        ),
        access: _Access.optional,
      );

  @override
  Future<String> fetchCommunityChapterContent(String chapterId) => _run(
    'chapter_content',
    (db) => api.communityChapterContent(db: db, chapterId: chapterId),
    access: _Access.optional,
  );

  @override
  Future<CommunityReviewApproval?> reviewSubmission(String kind) =>
      _run<CommunityReviewApproval?>(
        'review_submission',
        (db) async => _publicationReview(
          await api.communityReviewSubmission(db: db, kind: kind),
        ),
      );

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
  }) => _run(
    'publish_book',
    (db) async => _communityBookItem(
      await api.communityPublishBook(
        db: db,
        input: wire.CommunityBookDraft(
          approval: approval,
          title: title,
          author: author,
          description: description,
          genres: genres,
          chapterTitle: chapterTitle,
          chapterContent: chapterContent,
          language: language,
        ),
      ),
    ),
  );

  @override
  Future<void> rateCommunityChapter({
    required String chapterId,
    required int rating,
  }) => _run(
    'rate_chapter',
    (db) =>
        api.communityRateChapter(db: db, chapterId: chapterId, rating: rating),
  );

  @override
  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({int limit = 50}) =>
      _run(
        'art',
        (db) async => List<CharacterArtItem>.unmodifiable(
          (await api.communityArt(db: db, limit: limit)).map(_characterArtItem),
        ),
        access: _Access.optional,
      );

  @override
  Future<List<CharacterArtItem>> artForBook(
    String bookTitle, {
    required bool approved,
  }) => _run(
    'art_for_book',
    (db) async => List<CharacterArtItem>.unmodifiable(
      (await api.communityArtForBook(
        db: db,
        bookTitle: bookTitle,
        approved: approved,
      )).map(_characterArtItem),
    ),
    access: _Access.optional,
  );

  @override
  Future<Uint8List> artDetail(
    String artId,
    String approvedUrl, {
    required bool approved,
  }) => _run(
    'art_detail',
    (db) => api.communityArtDetail(
      db: db,
      artId: artId,
      approvedUrl: approvedUrl,
      approved: approved,
    ),
    access: _Access.public,
  );

  @override
  Future<void> reportArt(
    String artId,
    String reason, {
    required bool approved,
  }) => _run(
    'report_art',
    (db) => api.communityReportArt(
      db: db,
      artId: artId,
      reason: reason,
      approved: approved,
    ),
  );

  @override
  Future<Uint8List> artwork(String artId) => _run(
    'artwork',
    (db) => api.communityArtwork(db: db, artId: artId),
    access: _Access.public,
  );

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
  }) => _run(
    'submit_art',
    (db) async => _characterArtItem(
      await api.communitySubmitArt(
        db: db,
        input: wire.CommunityArtDraft(
          approval: approval,
          characterName: characterName,
          bookTitle: bookTitle,
          imageUrl: imageUrl,
          bookAuthor: bookAuthor,
          description: description,
          aiModel: aiModel,
          prompt: prompt,
          tags: tags,
        ),
      ),
    ),
  );

  @override
  Future<bool> toggleCharacterArtLike(String artId) => _run(
    'toggle_like',
    (db) => api.communityToggleLike(db: db, artId: artId),
  );

  @override
  Future<List<FeaturePluginItem>> fetchOfficialPlugins() => _run(
    'plugins',
    (db) async => List<FeaturePluginItem>.unmodifiable(
      (await api.communityPlugins(db: db)).map(_featurePluginItem),
    ),
    access: _Access.public,
  );

  @override
  Future<List<BadgeCatalogItem>> fetchAvailableBadges() => _run(
    'badges',
    (db) async => List<BadgeCatalogItem>.unmodifiable(
      (await api.communityBadges(db: db)).map(_badgeCatalogItem),
    ),
    access: _Access.optional,
  );

  @override
  Future<List<SpiritStoneTransaction>> fetchSpiritStoneTransactions({
    int limit = 50,
  }) => _run(
    'transactions',
    (db) async => List<SpiritStoneTransaction>.unmodifiable(
      (await api.communityTransactions(
        db: db,
        limit: limit,
      )).map(_spiritStoneTransaction),
    ),
  );

  @override
  Future<TitleShelf> fetchTitles() => _run('titles', (db) async {
    final result = await api.communityTitles(db: db);
    return (
      scope: result.scope,
      purchaseEnabled: result.purchaseEnabled,
      owned: List<OwnedTitle>.unmodifiable(
        result.owned.map(
          (item) => (
            id: item.id,
            name: item.name,
            rarity: item.rarity,
            active: item.active,
          ),
        ),
      ),
    );
  });

  @override
  Future<void> equipTitle({required String scope, String? titleId}) => _run(
    'equip_title',
    (db) => api.communityEquipTitle(db: db, scope: scope, titleId: titleId),
  );

  @override
  Future<int> purchaseTitle({
    required String scope,
    required String titleId,
    required int cost,
  }) => _run(
    'purchase_title',
    (db) => api.communityPurchaseTitle(
      db: db,
      scope: scope,
      titleId: titleId,
      cost: cost,
    ),
  );

  @override
  Future<DailyCheckinResult> claimDailyCheckIn({required String approval}) =>
      _run(
        'check_in',
        (db) async => _dailyCheckinResult(
          await api.communityClaimCheckIn(db: db, approval: approval),
        ),
      );

  @override
  Future<int> redeemBadge({
    required String approval,
    required String badgeId,
    required int cost,
  }) => _run(
    'spend',
    (db) => api.communitySpend(
      db: db,
      input: wire.CommunitySpend(
        approval: approval,
        itemType: 'BADGE',
        itemId: badgeId,
        cost: cost,
      ),
    ),
  );

  @override
  Future<void> submitPaymentProof({
    required String approval,
    required String badgeId,
    required String transactionId,
    required String paymentMethod,
    String proofImageUrl = '',
  }) => _run(
    'submit_proof',
    (db) => api.communitySubmitProof(
      db: db,
      input: wire.CommunityProofDraft(
        approval: approval,
        badgeId: badgeId,
        transactionId: transactionId,
        paymentMethod: paymentMethod,
        proofImageUrl: proofImageUrl,
      ),
    ),
  );

  @override
  Future<List<DeveloperPluginItem>> fetchDeveloperPlugins() => _run(
    'developer_plugins',
    (db) async => List<DeveloperPluginItem>.unmodifiable(
      (await api.communityDeveloperPlugins(db: db)).map(_developerPluginItem),
    ),
  );

  @override
  Future<DeveloperPluginItem> registerDeveloperPlugin({
    required String pluginId,
    required String pluginName,
    required String pluginVersion,
    required String description,
    String monetizationType = 'FREE',
  }) => _run(
    'register_plugin',
    (db) async => _developerPluginItem(
      await api.communityRegisterPlugin(
        db: db,
        input: wire.CommunityPluginDraft(
          pluginId: pluginId,
          pluginName: pluginName,
          pluginVersion: pluginVersion,
          description: description,
          monetizationType: monetizationType,
        ),
      ),
    ),
  );

  @override
  Future<List<PaymentProofItem>> fetchPendingPaymentProofs() => _run(
    'pending_proofs',
    (db) async => List<PaymentProofItem>.unmodifiable(
      (await api.communityPendingProofs(db: db)).map(_paymentProofItem),
    ),
  );

  @override
  Future<void> reviewPaymentProof({
    required String proofId,
    required ModerationStatus decision,
  }) => _run(
    'review_proof',
    (db) => api.communityReviewProof(
      db: db,
      input: wire.CommunityModeration(
        targetId: proofId,
        decision: wire.ModerationStatus.values.byName(decision.name),
        rejectionReason: '',
      ),
    ),
  );

  @override
  Future<List<CharacterArtItem>> fetchPendingCharacterArt() => _run(
    'pending_art',
    (db) async => List<CharacterArtItem>.unmodifiable(
      (await api.communityPendingArt(db: db)).map(_characterArtItem),
    ),
  );

  @override
  Future<void> reviewCharacterArt({
    required String artId,
    required ModerationStatus decision,
    String rejectionReason = '',
  }) => _run(
    'review_art',
    (db) => api.communityReviewArt(
      db: db,
      input: wire.CommunityModeration(
        targetId: artId,
        decision: wire.ModerationStatus.values.byName(decision.name),
        rejectionReason: rejectionReason,
      ),
    ),
  );

  @override
  Future<List<AdminUserItem>> fetchAdminUsers({
    String? search,
    int limit = 50,
  }) => _run(
    'admin_users',
    (db) async => List<AdminUserItem>.unmodifiable(
      (await api.communityAdminUsers(
        db: db,
        search: search,
        limit: limit,
      )).map(_adminUserItem),
    ),
  );

  @override
  Future<void> adminAssignBadge({
    required String userId,
    required String badgeId,
  }) => _run(
    'assign_badge',
    (db) => api.communityAssignBadge(db: db, userId: userId, badgeId: badgeId),
  );

  @override
  Future<void> postAnnouncement({
    required String title,
    required String body,
    String discordUrl = '',
  }) => _run(
    'announce',
    (db) => api.communityAnnounce(
      db: db,
      input: wire.CommunityAnnouncementDraft(
        title: title,
        body: body,
        discordUrl: discordUrl,
      ),
    ),
  );

  @override
  Future<List<RemoteBookReviewItem>> fetchBookReviews(String bookTitle) => _run(
    'book_reviews',
    (db) async => List<RemoteBookReviewItem>.unmodifiable(
      (await api.communityBookReviews(
        db: db,
        bookTitle: bookTitle,
      )).map(_remoteBookReviewItem),
    ),
    access: _Access.optional,
  );

  wire.CommunityReviewDraft _reviewInput(PublicReviewDraft draft) =>
      wire.CommunityReviewDraft(
        bookTitle: draft.bookTitle,
        chapterName: draft.chapterName,
        rating: draft.rating,
        reviewText: draft.reviewText,
      );

  @override
  Future<CommunityReviewApproval?> reviewPublication(PublicReviewDraft draft) =>
      _run<CommunityReviewApproval?>(
        'review_publication',
        (db) async => _publicationReview(
          await api.communityReviewPublication(
            db: db,
            input: _reviewInput(draft),
          ),
        ),
      );

  // Older HTTP hosts can return null for unsupported reviews.
  CommunityReviewApproval? _publicationReview(
    wire.CommunityReviewApproval? review,
  ) {
    if (review == null) return null;
    return (
      account: review.account,
      destination: review.destination,
      approval: review.approval,
    );
  }

  @override
  Future<RemoteBookReviewItem> publishBookReview(
    PublicReviewDraft draft,
    String approval,
  ) => _run(
    'publish_book_review',
    (db) async => _remoteBookReviewItem(
      await api.communityPublishBookReview(
        db: db,
        input: _reviewInput(draft),
        approval: approval,
      ),
    ),
  );

  @override
  Future<RemoteChapterReviewItem> publishChapterReview(
    PublicReviewDraft draft,
    String approval,
  ) => _run(
    'publish_chapter_review',
    (db) async => _remoteChapterReviewItem(
      await api.communityPublishChapterReview(
        db: db,
        input: _reviewInput(draft),
        approval: approval,
      ),
    ),
  );

  @override
  Future<RemoteBookReviewItem> submitBookReview({
    required String bookTitle,
    required int rating,
    required String reviewText,
  }) => _run(
    'submit_book_review',
    (db) async => _remoteBookReviewItem(
      await api.communitySubmitBookReview(
        db: db,
        input: wire.CommunityReviewDraft(
          bookTitle: bookTitle,
          chapterName: null,
          rating: rating,
          reviewText: reviewText,
        ),
      ),
    ),
  );

  @override
  Future<List<RemoteChapterReviewItem>> fetchChapterReviews(String bookTitle) =>
      _run(
        'chapter_reviews',
        (db) async => List<RemoteChapterReviewItem>.unmodifiable(
          (await api.communityChapterReviews(
            db: db,
            bookTitle: bookTitle,
          )).map(_remoteChapterReviewItem),
        ),
        access: _Access.optional,
      );

  @override
  Future<RemoteChapterReviewItem> submitChapterReview({
    required String bookTitle,
    required String chapterName,
    required int rating,
    required String reviewText,
  }) => _run(
    'submit_chapter_review',
    (db) async => _remoteChapterReviewItem(
      await api.communitySubmitChapterReview(
        db: db,
        input: wire.CommunityReviewDraft(
          bookTitle: bookTitle,
          chapterName: chapterName,
          rating: rating,
          reviewText: reviewText,
        ),
      ),
    ),
  );

  @override
  Future<List<RemoteGlossaryEntry>> fetchCommunityGlossaries({
    String? bookKey,
  }) => _run(
    'public_glossary',
    (db) async => List<RemoteGlossaryEntry>.unmodifiable(
      (await api.communityPublicGlossary(
        db: db,
        bookKey: bookKey,
      )).map(_remoteGlossaryEntry),
    ),
    access: _Access.optional,
  );

  @override
  Future<List<RemoteGlossaryEntry>> fetchMyGlossaries() => _run(
    'my_glossary',
    (db) async => List<RemoteGlossaryEntry>.unmodifiable(
      (await api.communityMyGlossary(db: db)).map(_remoteGlossaryEntry),
    ),
  );

  @override
  Future<void> syncGlossaryEntry({
    required String bookKey,
    required String bookTitle,
    required String sourceTerm,
    required String targetTerm,
    String termType = 'custom',
    String notes = '',
    bool isPublic = false,
  }) => _run(
    'sync_glossary',
    (db) => api.communitySyncGlossary(
      db: db,
      input: wire.CommunityGlossaryDraft(
        bookKey: bookKey,
        bookTitle: bookTitle,
        sourceTerm: sourceTerm,
        targetTerm: targetTerm,
        termType: termType,
        notes: notes,
        isPublic: isPublic,
      ),
    ),
  );

  @override
  Future<GlossaryUploadReview?> reviewReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  }) => _run<GlossaryUploadReview?>(
    'review_reading_glossary',
    (db) async => _glossaryReview(
      await api.communityReviewReadingGlossary(
        db: db,
        revision: revision,
        configRevision: configRevision,
        approvedUrl: approvedUrl,
      ),
    ),
  );

  GlossaryUploadReview? _glossaryReview(wire.GlossaryUploadReview? review) {
    if (review == null) return null;
    return (
      account: review.account,
      approval: review.approval,
      terms: List<GlossaryUploadTerm>.unmodifiable(
        review.terms.map(
          (term) => (
            id: term.id,
            enabled: term.enabled,
            bookKey: term.bookKey,
            bookTitle: term.bookTitle,
            sourceTerm: term.sourceTerm,
            targetTerm: term.targetTerm,
            termType: term.termType,
            notes: term.notes,
          ),
        ),
      ),
    );
  }

  @override
  Future<int> uploadReviewedGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
    required String approval,
    required List<String> selected,
  }) {
    final ids = List<String>.unmodifiable(selected);
    return _run(
      'upload_reviewed_glossary',
      (db) => api.communityUploadReviewedGlossary(
        db: db,
        revision: revision,
        configRevision: configRevision,
        approvedUrl: approvedUrl,
        approval: approval,
        selected: ids,
      ),
    );
  }

  @override
  Future<int> syncReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  }) => _run(
    'sync_reading_glossary',
    (db) => api.communitySyncReadingGlossary(
      db: db,
      revision: revision,
      configRevision: configRevision,
      approvedUrl: approvedUrl,
    ),
  );

  @override
  Future<List<RemoteAchievementItem>> fetchAchievements() => _run(
    'achievements',
    (db) async => List<RemoteAchievementItem>.unmodifiable(
      (await api.communityAchievements(db: db)).map(_remoteAchievementItem),
    ),
    access: _Access.optional,
  );

  @override
  Future<List<RemoteAchievementItem>> evaluateAchievements({
    required String approval,
  }) => _run(
    'evaluate_reviewed_achievements',
    (db) async => List<RemoteAchievementItem>.unmodifiable(
      (await api.communityEvaluateReviewedAchievements(
        db: db,
        approval: approval,
      )).map(_remoteAchievementItem),
    ),
  );
}
