import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';

Future<void> openCommunityPage(
  BuildContext context,
  CommunityRepository? repository,
  Widget Function({required CommunityRepository repository}) page,
) {
  final owner =
      repository ??
      AppServicesScope.maybeOf(context)?.community ??
      communityRepository;
  return Navigator.of(context)
      .push<void>(MaterialPageRoute(builder: (_) => page(repository: owner)));
}

CommunityIssue communityIssue(Object error) =>
    error is CommunityBackendException
    ? error.issue
    : CommunityIssue.unavailable;

String communityErrorText(AppStrings strings, Object error) =>
    strings.communityFailure(communityIssue(error));

extension CommunityFeedback on AppStrings {
  String communityFailure(CommunityIssue issue) => switch (issue) {
    CommunityIssue.unconfigured => cloudProjectHint,
    CommunityIssue.review => syncConfigReview,
    CommunityIssue.origin => syncConfigOrigin,
    CommunityIssue.storage => communityLocked,
    CommunityIssue.unavailable => syncConfigService,
    CommunityIssue.timeout => communityTimeout,
    CommunityIssue.tooLarge => communityTooLarge,
    CommunityIssue.invalidResponse => communityInvalidResponse,
    CommunityIssue.stale => communityStale,
    CommunityIssue.busy => communityBusy,
    CommunityIssue.credentials => communityCredentials,
    CommunityIssue.signedOut => syncConfigSignIn,
    CommunityIssue.forbidden => communityForbidden,
    CommunityIssue.adminOnly => syncConfigAdminOnly,
    CommunityIssue.developerOnly => communityDeveloperAccount,
    CommunityIssue.rejected => communityRejected,
    CommunityIssue.conflict => communityConflict,
    CommunityIssue.notFound => communityNotFound,
    CommunityIssue.consent => communityConsent,
    CommunityIssue.email => communityBadEmail,
    CommunityIssue.password => communityBadPassword,
    CommunityIssue.username => communityBadUsername,
    CommunityIssue.wallet => communityBadWallet,
    CommunityIssue.url => communityBadUrl,
    CommunityIssue.pluginId => communityBadPluginId,
    CommunityIssue.pluginName => communityBadPluginName,
    CommunityIssue.pluginVersion => communityBadVersion,
    CommunityIssue.bookTitle => communityBadBook,
    CommunityIssue.chapterContent => communityBadChapter,
    CommunityIssue.rating => communityBadRating,
    CommunityIssue.character => communityBadCharacter,
    CommunityIssue.proof => communityBadProof,
    CommunityIssue.announcement => communityBadAnnouncement,
    CommunityIssue.reviewText => communityBadReview,
    CommunityIssue.term => communityBadTerm,
    CommunityIssue.spend => communityBadSpend,
    CommunityIssue.partial => communityPartial,
  };

  String accountName(CloudProfile profile) =>
      profile.effectiveName.isEmpty ? communityReader : profile.effectiveName;

  String accountLevel(CloudProfile profile) => communityLevel(
    profile.level,
    profile.levelTitle.isEmpty ? communityNovice : profile.levelTitle,
  );

  String accountSummary(CloudProfile profile) {
    final level = accountLevel(profile);
    final balance = communityStones(profile.spiritStones);
    return profile.isAdmin
        ? communityLevelAdmin(level, balance)
        : communityLevelBalance(level, balance);
  }

  String dailyReward(DailyCheckinResult result) => result.alreadyClaimed
      ? communityCheckedIn(result.streakDay)
      : communityClaimed(communityStones(result.reward), result.streakDay);
}

Future<void> claimCommunityReward(
  BuildContext context,
  CommunityRepository repository,
  Future<void> Function() reload,
) async {
  try {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.communityDailyReward,
      s.communityWalletAccount,
      action: s.communityCheckIn,
    );
    if (!approved || !context.mounted) return;
    final result = await repository.claimDailyCheckIn();
    if (!context.mounted) return;
    notify(context, context.l10n.dailyReward(result));
    await reload();
  } on CommunityBackendException catch (error) {
    if (context.mounted) {
      notify(context, context.l10n.communityFailure(error.issue));
    }
  }
}

/// Account and catalog pages share the same recovery paths.
class CommunityErrorPanel extends StatelessWidget {
  const CommunityErrorPanel({
    super.key,
    required this.title,
    required this.issue,
    required this.retry,
  });

  final String title;
  final CommunityIssue issue;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return EmptyPanel(
      title: title,
      message: s.communityFailure(issue),
      icon: Icons.cloud_off_rounded,
      action: Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.tonal(onPressed: retry, child: Text(s.retry)),
          if (issue == CommunityIssue.unconfigured ||
              issue == CommunityIssue.origin ||
              issue == CommunityIssue.review)
            OutlinedButton(
              onPressed: () async {
                await showSyncAndBackupConfig(context);
                if (context.mounted) retry();
              },
              child: Text(s.communityConfigure),
            ),
        ],
      ),
    );
  }
}
