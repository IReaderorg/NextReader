part of 'app_strings.dart';

extension CommunityStrings on AppStrings {
  String communityJoined(String date) => _text(
    'community.joined',
    'Joined {0}',
    [date],
  );
  String communityLastClaim(String date) => _text(
    'community.lastClaim',
    'Last check-in {0}',
    [date],
  );
  String get communityAllReaders => _text(
    'community.allReaders',
    'All readers',
  );
  String get communityReviewBalance => _text(
    'community.reviewBalance',
    'Redemption could not be confirmed. Refresh your balance and check your badges before trying again.',
  );
  String get profileLoadAvatar => _text(
    'community.profileLoadAvatar',
    'Load profile photo',
  );
  String profileAvatarNotice(String value) => _text(
    'community.profileAvatarNotice',
    'Load this photo once from {0}? The host can see the request and your IP address. No account credentials are sent.',
    [value],
  );
  String get profileLocalFavorites => _text(
    'community.profileLocalFavorites',
    'Favorite books on this device',
  );
  String get profileComment => _text(
    'community.profileComment',
    'Add a profile comment',
  );
  String get profileCommentAudience => _text(
    'community.profileCommentAudience',
    'Post publicly on your profile with your account. Write up to 500 characters. Avoid private information.',
  );
  String get profilePost => _text(
    'community.profilePost',
    'Post publicly',
  );
  String get profilePosted => _text(
    'community.profilePosted',
    'Comment posted.',
  );
  String profileCountLimit(String value) => _text(
    'community.profileCountLimit',
    '{0}+',
    [value],
  );
  String get profileSocial => _text(
    'community.profileSocial',
    'Followers and profile comments',
  );
  String get profileLoadSocial => _text(
    'community.profileLoadSocial',
    'Load follow counts and the latest 20 comments from Supabase',
  );
  String profileFollowers(String value) => _text(
    'community.profileFollowers',
    'Followers · {0}',
    [value],
  );
  String profileFollowing(String value) => _text(
    'community.profileFollowing',
    'Following · {0}',
    [value],
  );
  String get profileNoComments => _text(
    'community.profileNoComments',
    'No comments yet',
  );
  String get profileCommentsUnavailable => _text(
    'community.profileCommentsUnavailable',
    'Comments are unavailable for this project.',
  );
  String communityLevelShort(String value) => _text(
    'community.communityLevelShort',
    'Lv {0}',
    [value],
  );
  String communityNextLevel(String value) => _text(
    'community.communityNextLevel',
    'Next level · {0}',
    [value],
  );
  String get communityCurious => _text(
    'community.communityCurious',
    'Curious Reader',
  );
  String get communityAvid => _text(
    'community.communityAvid',
    'Avid Reader',
  );
  String get communityBookworm => _text(
    'community.communityBookworm',
    'Bookworm',
  );
  String get communityMaster => _text(
    'community.communityMaster',
    'Master Reader',
  );
  String get communityLegend => _text(
    'community.communityLegend',
    'Literary Legend',
  );
  String get communityDeity => _text(
    'community.communityDeity',
    'Reading Deity',
  );
  String get communityNightOwl => _text(
    'community.communityNightOwl',
    'Night Owl',
  );
  String get communitySpeedReader => _text(
    'community.communitySpeedReader',
    'Speed Reader',
  );
  String get communityStreakMaster => _text(
    'community.communityStreakMaster',
    'Streak Master',
  );
  String get communityChapterHunter => _text(
    'community.communityChapterHunter',
    'Chapter Hunter',
  );
  String get communityGenreExplorer => _text(
    'community.communityGenreExplorer',
    'Genre Explorer',
  );
  String get communityShop => _text(
    'community.communityShop',
    'Spirit Stone Shop',
  );
  String get communityYourBalance => _text(
    'community.communityYourBalance',
    'Your balance',
  );
  String get communityTitles => _text(
    'community.communityTitles',
    'Titles',
  );
  String get communityTitlesReadOnly => _text(
    'community.communityTitlesReadOnly',
    'Browse title prices. Purchases are unavailable because the server can charge twice for the same title.',
  );
  String get communityRare => _text(
    'community.communityRare',
    'Rare',
  );
  String get communityEpic => _text(
    'community.communityEpic',
    'Epic',
  );
  String get communityLegendary => _text(
    'community.communityLegendary',
    'Legendary',
  );
  String get communityCommon => _text(
    'community.communityCommon',
    'Common',
  );
  String get communityHall => _text(
    'community.communityHall',
    'Hall of Readers',
  );
  String get communityRankBasis => _text(
    'community.communityRankBasis',
    'Ranked by reading time',
  );
  String get profileConversation => _text(
    'community.profileConversation',
    'Join the conversation',
  );
  String get communityHub => _text('community.hub', 'Community Hub');
  String get communityHubBrowse => _text(
    'community.hubBrowse',
    'Leaderboards, stories, artwork, Feature Store and Spirit Stones',
  );
  String get communityHubSettings => _text(
    'community.hubSettings',
    'Leaderboards, profile, stories, artwork and moderation tools',
  );
  String get communityHubKeywords => _text(
    'community.hubKeywords',
    'community leaderboard profile stories art gallery developer admin donations',
  );
  String get communityStoreBrowse => _text(
    'community.storeBrowse',
    'Explore plugins, themes, audio packs and supporter badges',
  );
  String get communityStoreKeywords => _text(
    'community.storeKeywords',
    'store plugins spirit stones themes perks entitlements badges',
  );
  String get communityProfileAudience => _text(
    'community.profileAudience',
    'Only changed fields are sent to your community profile. Some projects allow changes only to your username and wallet address. Leave display name and bio unchanged on those projects.',
  );
  String get communityStoryAudience => _text(
    'community.storyAudience',
    'Publishing shares the book details and first chapter with the community under your profile name.',
  );
  String get communityArtAudience => _text(
    'community.artAudience',
    'Moderators will review your submission. Approved artwork and your profile name may appear in the gallery.',
  );
  String get communityProofAudience => _text(
    'community.proofAudience',
    'Administrators will receive the payment details and any screenshot link you provide. Hide unrelated personal details first.',
  );
  String get communityConfirmRegister => _text(
    'community.confirmRegister',
    'Send the plugin ID, name, version and description to your developer account?',
  );
  String get communityConfirmAnnouncement => _text(
    'community.confirmAnnouncement',
    'Publish the title and message for everyone in this community to read?',
  );
  String get communityBackendMissing =>
      _text('community.backendMissing', 'Supabase backend not configured');
  String get communityBackendHint => _text(
    'community.backendHint',
    'Add your Supabase project URL and public key to access profiles, leaderboards, stories, artwork and badges. Public catalogs and Discord are available when configured.',
  );
  String get communityConfigure =>
      _text('community.configure', 'Configure Supabase');
  String get communitySignIn =>
      _text('community.signIn', 'Sign in to Supabase');
  String get communitySettings =>
      _text('community.settings', 'Supabase settings');
  String get communityCheckIn => _text('community.checkIn', 'Check in');
  String communityCheckedIn(int day) => _text(
    'community.checkedIn',
    'Already checked in today. Day {0} in a row.',
    [formatNumber(day)],
  );
  String communityClaimed(String reward, int day) => _text(
    'community.claimed',
    'You earned {0}. Day {1} in a row.',
    [reward, formatNumber(day)],
  );
  String get communityAnnouncements =>
      _text('community.announcements', 'Announcements');
  String get communityDiscovery =>
      _text('community.discovery', 'Community & discovery');
  String get communityRankings =>
      _text('community.rankings', 'Online Leaderboards');
  String get communityRankingsHint =>
      _text('community.rankingsHint', 'Reading and donation rankings');
  String get communityStories =>
      _text('community.stories', 'Community Stories');
  String get communityStoriesHint => _text(
    'community.storiesHint',
    'Read community stories or publish your own',
  );
  String get communityArtHint => _text(
    'community.artHint',
    'Browse character artwork and share your favorites',
  );
  String get communityStoreSection =>
      _text('community.storeSection', 'Store & support');
  String get communityStoreHint =>
      _text('community.storeHint', 'IReader plugins and community badges');
  String get communityWallet =>
      _text('community.wallet', 'Spirit Stones & Donations');
  String communityWalletBalance(String balance) => _text(
    'community.walletBalance',
    '{0} · Daily check-in and payment proofs',
    [balance],
  );
  String get communityWalletHint =>
      _text('community.walletHint', 'View transactions and support IReader');
  String get communityPortals =>
      _text('community.portals', 'Creators & moderation');
  String get communityDeveloperHint =>
      _text('community.developerHint', 'Manage your plugins and releases');
  String get communityDeveloperRestricted => _text(
    'community.developerRestricted',
    'Requires a developer badge or an administrator account',
  );
  String get communityAdminTools =>
      _text('community.adminTools', 'Admin & Moderation Tools');
  String get communityAdminHint =>
      _text('community.adminHint', 'Review payments, artwork and accounts');
  String get communityAdminRestricted => _text(
    'community.adminRestricted',
    'Only administrators can access these tools',
  );
  String get communityAdmin => _text('community.admin', 'Admin');
  String get communitySupporter => _text('community.supporter', 'Supporter');
  String get communityReader => _text('community.reader', 'Reader');
  String get communityNovice => _text('community.novice', 'Novice Reader');
  String communityLevel(int level, String title) =>
      _text('community.level', 'Lv. {0} {1}', [formatNumber(level), title]);
  String communityLevelBalance(String level, String balance) =>
      _text('community.levelBalance', '{0} · {1}', [level, balance]);
  String communityLevelAdmin(String level, String balance) =>
      _text('community.levelAdmin', '{0} · {1} · Admin', [level, balance]);
  String get communityAccountCreated => _text(
    'community.accountCreated',
    'Account created. Confirm your email before signing in.',
  );
  String communitySignedUp(String name) =>
      _text('community.signedUp', 'Account created. Signed in as {0}.', [name]);
  String communitySignedIn(String name) =>
      _text('community.signedIn', 'Signed in as {0}.', [name]);
  String get communitySignedOut =>
      _text('community.signedOut', 'Signed out of Supabase.');
  String get communityResetSent =>
      _text('community.resetSent', 'Password reset email requested.');
  String get communityNoUnlocks =>
      _text('community.noUnlocks', 'No new achievements yet.');
  String get communityEditProfile =>
      _text('community.editProfile', 'Edit profile');
  String get communityUsername =>
      _text('community.username', 'Username (at least 3 characters)');
  String get communityDisplayName =>
      _text('community.displayName', 'Display name');
  String get communityBio => _text('community.bio', 'Bio');
  String get communityEthWallet =>
      _text('community.ethWallet', 'Ethereum wallet address (optional)');
  String get communityProfileSaved =>
      _text('community.profileSaved', 'Profile updated.');
  String get communityProfileHint => _text(
    'community.profileHint',
    'Add your Supabase URL and public key in Sync & Cloud Backup to sign in.',
  );
  String get communityNewAccount =>
      _text('community.newAccount', 'Create a Supabase account');
  String get communityEmail => _text('community.email', 'Email');
  String get communityOptionalUsername =>
      _text('community.optionalUsername', 'Username (optional)');
  String get communityCreate => _text('community.create', 'Create account');
  String get communityExistingAccount =>
      _text('community.existingAccount', 'Already have an account? Sign in');
  String get communityNeedAccount =>
      _text('community.needAccount', 'Need an account? Sign up');
  String get communityResetPassword =>
      _text('community.resetPassword', 'Reset password');
  String communityXp(int points) =>
      _text('community.xp', '{0} XP', [formatNumber(points)]);
  String get communityNoBadges =>
      _text('community.noBadges', 'No badges earned yet');
  String get communityNoBadgesHint =>
      _text('community.noBadgesHint', 'Badges you earn will appear here.');
  String get communityPrimary => _text('community.primary', 'Primary');
  String get communityNoAchievements =>
      _text('community.noAchievements', 'No achievements available');
  String get communityNoAchievementsHint => _text(
    'community.noAchievementsHint',
    'New achievements will appear here when available.',
  );
  String communityProgress(int value, int goal, String tier, int points) =>
      _text('community.progress', '{0}/{1} · {2} · +{3} XP', [
        formatNumber(value),
        formatNumber(goal),
        tier,
        formatNumber(points),
      ]);
  String get communityEvaluateAchievements =>
      _text('community.evaluateAchievements', 'Evaluate achievements');
  String get communityEvaluateHint => _text(
    'community.evaluateHint',
    'Check your account for new achievements.',
  );
  String get communityStatsSynced => _text(
    'community.statsSynced',
    'Reading stats shared with the leaderboard.',
  );
  String get communitySyncStats =>
      _text('community.syncStats', 'Sync my stats');
  String get communityShareSpeed => _text(
    'community.shareSpeed',
    'Also share my measured average words per minute with this project for this sync, if available.',
  );
  String get communityShareStats => _text(
    'community.shareStats',
    'Share your reading time, chapter and book counts, and streaks with your project’s leaderboard? Other readers may see them with your username.',
  );
  String get communityDonations => _text('community.donations', 'Donations');
  String get communityRankingFailed =>
      _text('community.rankingFailed', 'Could not load leaderboard');
  String get communityNoRanking =>
      _text('community.noRanking', 'No leaderboard entries yet');
  String get communityNoRankingHint => _text(
    'community.noRankingHint',
    'Sign in and sync your reading stats to join the leaderboard.',
  );
  String communityRank(int rank) =>
      _text('community.rank', '#{0}', [formatNumber(rank)]);
  String communityYou(String name) =>
      _text('community.you', '{0} (You)', [name]);
  String communityMinutes(int count) =>
      _text('community.minutes', '{0} min', [formatNumber(count)]);
  String communityReadingStats(int chapters, int books, int days) => _text(
    'community.readingStats',
    'Chapters {0} · Books {1} · Streak {2}d',
    [formatNumber(chapters), formatNumber(books), formatNumber(days)],
  );
  String get communityNoDonors =>
      _text('community.noDonors', 'No supporters ranked yet');
  String get communityNoDonorsHint => _text(
    'community.noDonorsHint',
    'Supporters appear here after their badges are approved.',
  );
  String communityDollars(String amount) =>
      _text('community.dollars', '\${0}', [amount]);
  String communityPair(String first, String second) =>
      _text('community.pair', '{0} · {1}', [first, second]);
  String get communityPublishStory =>
      _text('community.publishStory', 'Publish Community Book');
  String get communityGenres =>
      _text('community.genres', 'Genres (comma-separated)');
  String get communityFirstChapter =>
      _text('community.firstChapter', 'First chapter');
  String get communityChapterText =>
      _text('community.chapterText', 'Chapter text');
  String get communityPublish => _text('community.publish', 'Publish');
  String get communityPublishedStory =>
      _text('community.publishedStory', 'Book published in Community Stories.');
  String get communitySearchStories =>
      _text('community.searchStories', 'Search by title or author');
  String get communityStoriesFailed =>
      _text('community.storiesFailed', 'Could not load community stories');
  String get communityNoStories =>
      _text('community.noStories', 'No community stories found');
  String get communityNoStoriesHint => _text(
    'community.noStoriesHint',
    'Try a different title or author, or publish the first story.',
  );
  String get communityUnknownAuthor =>
      _text('community.unknownAuthor', 'Unknown author');
  String communityStoryInfo(String author, String chapters, String views) =>
      _text('community.storyInfo', '{0} · {1} · {2}', [
        author,
        chapters,
        views,
      ]);
  String get communityNoChapters =>
      _text('community.noChapters', 'No chapters yet');
  String get communityNoChaptersHint => _text(
    'community.noChaptersHint',
    'No translated chapters have been submitted for this book.',
  );
  String communityRating(String language, String score) =>
      _text('community.rating', '{0} · ★ {1}', [language, score]);
  String get communitySubmitArtTitle =>
      _text('community.submitArtTitle', 'Submit Character Art');
  String get communityCharacterName =>
      _text('community.characterName', 'Character name');
  String get communityImageUrl =>
      _text('community.imageUrl', 'HTTPS image URL (required)');
  String get communityModel =>
      _text('community.model', 'AI model or drawing tool (optional)');
  String get communitySubmit => _text('community.submit', 'Submit');
  String get communityArtSubmitted =>
      _text('community.artSubmitted', 'Artwork submitted for review.');
  String get communitySubmitArt => _text('community.submitArt', 'Submit art');
  String get communityGalleryFailed =>
      _text('community.galleryFailed', 'Could not load gallery');
  String get communityNoArt =>
      _text('community.noArt', 'No approved character art yet');
  String get communityNoArtHint =>
      _text('community.noArtHint', 'Approved artwork will appear here.');
  String communityByArtist(String name) =>
      _text('community.byArtist', 'By {0}', [name]);
  String communityByModel(String name, String model) =>
      _text('community.byModel', 'By {0} · {1}', [name, model]);
  String get communityLike => _text('community.like', 'Like artwork');
  String get communityUnlike => _text('community.unlike', 'Remove like');
  String communityArtImage(String name) =>
      _text('community.artImage', 'Artwork of {0}', [name]);
  String get communityArtUnavailable =>
      _text('community.artUnavailable', 'Artwork unavailable');
  String get communityFantasy => _text('community.fantasy', 'Fantasy');
  String get communityChapterOne => _text('community.chapterOne', 'Chapter 1');
  String communityUnlockedBadge(String badge, String balance) => _text(
    'community.unlockedBadge',
    'Unlocked {0}. Remaining balance is {1}.',
    [badge, balance],
  );
  String get communityPlugins =>
      _text('community.plugins', 'Official IReader plugin catalog');
  String get communityPluginsFailed =>
      _text('community.pluginsFailed', 'Could not load plugin repository');
  String get communityNoPlugins =>
      _text('community.noPlugins', 'No plugins listed in repository');
  String get communityNoPluginsHint => _text(
    'community.noPluginsHint',
    'The configured catalog has no entries.',
  );
  String communityPluginBy(String version, String author) =>
      _text('community.pluginBy', 'v{0} · by {1}', [version, author]);
  String communityPluginDetails(
    String version,
    String author,
    String platforms,
  ) => _text('community.pluginDetails', 'v{0} · by {1} · {2}', [
    version,
    author,
    platforms,
  ]);
  String get communityFree => _text('community.free', 'Free');
  String communityPrice(String model, String amount, String currency) =>
      _text('community.price', '{0} · {1} {2}', [model, amount, currency]);
  String communityPackageCopied(String name) => _text(
    'community.packageCopied',
    'Copied the package link for {0}.',
    [name],
  );
  String get communityOwned => _text('community.owned', 'Owned');
  String communityRedeem(String badge, String amount) =>
      _text('community.redeem', 'Spend {1} to unlock {0}?', [badge, amount]);
  String get communityRedeemAction => _text('community.redeemAction', 'Redeem');
  String get communityProofTitle =>
      _text('community.proofTitle', 'Submit badge payment proof');
  String get communityBadgeId => _text('community.badgeId', 'Badge ID');
  String get communityPaymentMethod =>
      _text('community.paymentMethod', 'Payment method');
  String get communityPaymentExample =>
      _text('community.paymentExample', 'PayPal or cryptocurrency');
  String get communityTransactionId =>
      _text('community.transactionId', 'Transaction ID');
  String get communityProofUrl =>
      _text('community.proofUrl', 'HTTPS screenshot URL (optional)');
  String get communitySubmitProof =>
      _text('community.submitProof', 'Submit proof');
  String get communityProofSubmitted => _text(
    'community.proofSubmitted',
    'Payment proof submitted for administrator review.',
  );
  String get communityServerFailed =>
      _text('community.serverFailed', 'Could not reach Supabase');
  String get communityWalletSignIn => _text(
    'community.walletSignIn',
    'Sign in to view your Spirit Stones wallet',
  );
  String get communityWalletAccount => _text(
    'community.walletAccount',
    'Your account keeps your balance and daily check-in rewards in sync.',
  );
  String get communityDailyReward =>
      _text('community.dailyReward', 'Claim daily check-in');
  String get communitySupport =>
      _text('community.support', 'Support IReader and claim badges');
  String get communityDonationLink =>
      _text('community.donationLink', 'Official donation link');
  String get communityDonationCopied =>
      _text('community.donationCopied', 'Donation link copied.');
  String get communityCopyLink => _text('community.copyLink', 'Copy link');
  String get communityProofHint => _text(
    'community.proofHint',
    'Send a transaction receipt for administrator verification.',
  );
  String get communityLedger =>
      _text('community.ledger', 'Spirit Stones ledger');
  String get communityNoTransactions =>
      _text('community.noTransactions', 'No transactions recorded yet');
  String communityCredited(int amount) =>
      _text('community.credited', '+{0}', [formatNumber(amount)]);
  String communityCopyPackage(String name) =>
      _text('community.copyPackage', 'Copy package link for {0}', [name]);
  String get communityPluginRegistered =>
      _text('community.pluginRegistered', 'Plugin registered.');
  String get communityLoginRequired =>
      _text('community.loginRequired', 'Sign in required');
  String get communityDeveloperAccount => _text(
    'community.developerAccount',
    'Sign in with a developer badge or an administrator account.',
  );
  String get communityDeveloperAccess =>
      _text('community.developerAccess', 'Developer access required');
  String communityDeveloperDenied(String email) => _text(
    'community.developerDenied',
    '{0} needs a developer badge or administrator access to manage plugins.',
    [email],
  );
  String get communityRegisterTitle =>
      _text('community.registerTitle', 'Register a plugin');
  String get communityPluginId =>
      _text('community.pluginId', 'Plugin ID (e.g. dev.reader.pack)');
  String get communityPluginName =>
      _text('community.pluginName', 'Plugin display name');
  String get communityVersion =>
      _text('community.version', 'Version (e.g. 1.0.0)');
  String get communityRegister =>
      _text('community.register', 'Register plugin');
  String get communityMyPlugins => _text('community.myPlugins', 'Your plugins');
  String get communityNoneRegistered =>
      _text('community.noneRegistered', 'No plugins registered yet');
  String communityPluginVersion(String name, String version) =>
      _text('community.pluginVersion', '{0} · v{1}', [name, version]);
  String get communityPublished => _text('community.published', 'Published');
  String get communityDraft => _text('community.draft', 'Draft');
  String communityGiveBadge(String name) =>
      _text('community.giveBadge', 'Assign badge to {0}', [name]);
  String get communityAssign => _text('community.assign', 'Assign');
  String get communityAssigned =>
      _text('community.assigned', 'Badge assigned.');
  String get communityAdminAccess =>
      _text('community.adminAccess', 'Supabase Admin privilege required');
  String get communityAdminAccount =>
      _text('community.adminAccount', 'Sign in with an administrator account.');
  String communityAdminDenied(String email) => _text(
    'community.adminDenied',
    '{0} has no administrator access to this project.',
    [email],
  );
  String get communityPendingPayments =>
      _text('community.pendingPayments', 'Pending payment proofs');
  String get communityNonePending =>
      _text('community.nonePending', 'No pending payment proofs');
  String communityProofInfo(String badge, String method) =>
      _text('community.proofInfo', 'Badge {0} · {1}', [badge, method]);
  String communityTransactionInfo(String transaction, String user) => _text(
    'community.transactionInfo',
    'Transaction {0} · User {1}',
    [transaction, user],
  );
  String get communityApproveProof =>
      _text('community.approveProof', 'Approve payment proof');
  String get communityApprovedProof => _text(
    'community.approvedProof',
    'Payment proof approved and badge granted.',
  );
  String get communityRejectProof =>
      _text('community.rejectProof', 'Reject payment proof');
  String get communityRejectedProof =>
      _text('community.rejectedProof', 'Payment proof rejected.');
  String get communityPendingArt =>
      _text('community.pendingArt', 'Pending character art');
  String get communityNoPendingArt =>
      _text('community.noPendingArt', 'No pending character art');
  String get communityApproveArt =>
      _text('community.approveArt', 'Approve art');
  String communityApprovedArt(String name) =>
      _text('community.approvedArt', 'Approved “{0}”.', [name]);
  String get communityRejectArt => _text('community.rejectArt', 'Reject art');
  String communityRejectedArt(String name) =>
      _text('community.rejectedArt', 'Rejected “{0}”.', [name]);
  String get communityAnnouncement =>
      _text('community.announcement', 'Post community announcement');
  String get communityAnnouncementTitle =>
      _text('community.announcementTitle', 'Announcement title');
  String get communityAnnouncementBody =>
      _text('community.announcementBody', 'Announcement body');
  String get communityPosted =>
      _text('community.posted', 'Announcement posted.');
  String get communityPost => _text('community.post', 'Publish announcement');
  String get communityUsers => _text('community.users', 'Users');
  String get communitySearchUsers =>
      _text('community.searchUsers', 'Search users');
  String get communityNoUsers => _text('community.noUsers', 'No users found');
  String get communityAssignBadge =>
      _text('community.assignBadge', 'Assign badge');
  String communityAdminEmail(String email) =>
      _text('community.adminEmail', '{0} · Admin', [email]);
  String communitySupporterEmail(String email) =>
      _text('community.supporterEmail', '{0} · Supporter', [email]);
  String communityAdminSupporter(String email) =>
      _text('community.adminSupporter', '{0} · Admin · Supporter', [email]);
  String get communityLocked => _text(
    'community.locked',
    'Unlock secure storage to use your community account.',
  );
  String get communityTimeout => _text(
    'community.timeout',
    'The service took too long to respond. Check your connection and try again.',
  );
  String get communityTooLarge => _text(
    'community.tooLarge',
    'The request or response exceeds the size limit.',
  );
  String get communityInvalidResponse => _text(
    'community.invalidResponse',
    'The service returned an unreadable response. Refresh to try again.',
  );
  String get communityStale => _text(
    'community.stale',
    'Your account or project changed. Refresh before continuing.',
  );
  String get communityBusy => _text(
    'community.busy',
    'Another request is still in progress. Try again shortly.',
  );
  String get communityCredentials => _text(
    'community.credentials',
    'Check your email and password and try signing in again.',
  );
  String get communityForbidden => _text(
    'community.forbidden',
    'Your account does not have permission for this action.',
  );
  String get communityRejected => _text(
    'community.rejected',
    'The service declined this request. Check the details and try again.',
  );
  String get communityConflict => _text(
    'community.conflict',
    'This entry has changed or already exists. Refresh and check it before retrying.',
  );
  String get communityNotFound => _text(
    'community.notFound',
    'This item is no longer available. Refresh the list.',
  );
  String get communityConsent => _text(
    'community.consent',
    'Confirm sharing before syncing reading stats.',
  );
  String get communityBadEmail =>
      _text('community.badEmail', 'Enter a valid email address.');
  String get communityBadPassword => _text(
    'community.badPassword',
    'Use a password with at least 6 characters.',
  );
  String get communityBadUsername =>
      _text('community.badUsername', 'Check your username and try again.');
  String get communityBadWallet =>
      _text('community.badWallet', 'Enter a valid Ethereum wallet address.');
  String get communityBadUrl =>
      _text('community.badUrl', 'Enter a public HTTPS link.');
  String get communityBadPluginId => _text(
    'community.badPluginId',
    'Use 3 to 64 lowercase letters, digits, dots, underscores or hyphens for the plugin ID.',
  );
  String get communityBadPluginName => _text(
    'community.badPluginName',
    'Enter a plugin name with at least 2 characters.',
  );
  String get communityBadVersion =>
      _text('community.badVersion', 'Enter a version such as 1.0.0.');
  String get communityBadBook =>
      _text('community.badBook', 'Enter the book title.');
  String get communityBadChapter =>
      _text('community.badChapter', 'Enter the chapter title and text.');
  String get communityBadRating =>
      _text('community.badRating', 'Choose a rating from 1 to 5.');
  String get communityBadCharacter => _text(
    'community.badCharacter',
    'Enter the character name, book title and image link.',
  );
  String get communityBadProof => _text(
    'community.badProof',
    'Check the badge ID, payment method and transaction ID.',
  );
  String get communityBadAnnouncement => _text(
    'community.badAnnouncement',
    'Enter a title and announcement text.',
  );
  String get communityBadReview =>
      _text('community.badReview', 'Enter the review text.');
  String get communityBadTerm =>
      _text('community.badTerm', 'Enter the original term and translation.');
  String get communityBadSpend => _text(
    'community.badSpend',
    'Check the item and your Spirit Stones balance.',
  );
  String get communityPartial => _text(
    'community.partial',
    'Part of this change was saved. Refresh and check the result before trying again.',
  );
  String get communityDiscord => _text('community.discord', 'Discord');
  String get communityNotice =>
      _text('community.notice', 'Community announcement');
  String communityStones(int count) => _plural(
    'community.stones',
    count,
    const {'one': '{0} Spirit Stone', 'other': '{0} Spirit Stones'},
  );
  String communityMembers(int count) =>
      _plural('community.members', count, const {
        'one': '{0} member online on Discord',
        'other': '{0} members online on Discord',
      });
  String communityViews(int count) => _plural('community.views', count, const {
    'one': '{0} view',
    'other': '{0} views',
  });
  String communityUnlocked(int count) =>
      _plural('community.unlocked', count, const {
        'one': '{0} achievement unlocked!',
        'other': '{0} achievements unlocked!',
      });
  String communityBadges(int count) => _plural(
    'community.badges',
    count,
    const {'one': '{0} badge', 'other': '{0} badges'},
  );
  String communityStreak(int count) => _plural(
    'community.streak',
    count,
    const {'one': '{0} day in a row', 'other': '{0} days in a row'},
  );
}
