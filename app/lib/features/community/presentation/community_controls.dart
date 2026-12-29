import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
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

String formatCommunityDate(BuildContext context, String value) {
  final date = DateTime.tryParse(value);
  if (date == null) return value;
  return MaterialLocalizations.of(context).formatMediumDate(date.toLocal());
}

class CheckedInBadge extends StatelessWidget {
  const CheckedInBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: dark ? .35 : .65),
        borderRadius: Space.pill,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.sm + 2,
          vertical: Space.xs + 2,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_rounded, size: 15, color: colors.primary),
            const SizedBox(width: 4),
            Text(
              context.l10n.done,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One local account review per dialog, including retries of the same draft.
mixin CommunitySubmissionPrompt<T extends StatefulWidget> on State<T> {
  bool _reviewing = false;
  ModalRoute<dynamic>? _prompt;
  int _connection = 0;
  bool _claiming = false;
  bool get claimingCommunityReward => _claiming;

  void invalidateCommunityPrompt() {
    ++_connection;
    _reviewing = false;
    _claiming = false;
    _dismissPrompt();
  }

  void _dismissPrompt() {
    final prompt = _prompt;
    if (prompt == null) return;
    _prompt = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
    });
  }

  @override
  void dispose() {
    invalidateCommunityPrompt();
    super.dispose();
  }

  Future<String?> reviewCommunitySubmission({
    required CommunityRepository repository,
    required String kind,
    required bool Function() current,
    bool Function(CommunityReviewApproval)? matchesReview,
    required String title,
    required String hint,
    required String action,
    List<PromptField> fields = const [],
    Future<void> Function(List<String>, String)? submit,
  }) async {
    if (_reviewing || !mounted) return null;
    final connection = _connection;
    final page = ModalRoute.of(context);
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    var revoked = false;
    bool restricted() =>
        owner?.sealed == true ||
        owner?.coverSession != session ||
        reading?.incognito == true;
    bool active() =>
        mounted &&
        connection == _connection &&
        !revoked &&
        page?.isActive == true &&
        current() &&
        !restricted() &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    bool visible() => active() && page?.isCurrent == true;
    if (!visible()) return null;
    void revoke() {
      revoked = true;
      if (connection == _connection) _dismissPrompt();
    }

    void watch() {
      if (restricted()) revoke();
    }

    void remember(ModalRoute<dynamic> route) {
      _prompt = route;
      if (!mounted || revoked) _dismissPrompt();
    }

    _reviewing = true;
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed) revoke();
      },
    );
    owner?.addListener(watch);
    reading?.addListener(watch);
    try {
      final review = await repository.reviewSubmission(kind);
      if (!mounted || !visible()) return null;
      final s = context.l10n;
      if (review == null ||
          review.account.trim().isEmpty ||
          review.destination.trim().isEmpty ||
          review.approval.trim().isEmpty) {
        notify(context, s.communityInvalidResponse);
        return null;
      }
      if (matchesReview != null && !matchesReview(review)) {
        notify(context, s.communityStale);
        return null;
      }
      final detail = [
        hint,
        s.communitySignedIn('\u2068${review.account}\u2069'),
      ].join('\n\n');
      if (submit == null) {
        final approved = await confirmReaderAction(
          context,
          title,
          detail,
          action: action,
          onRoute: remember,
        );
        return approved && visible() ? review.approval : null;
      }
      final result = await showInputPrompt(
        context,
        title: title,
        hint: detail,
        action: action,
        fields: fields,
        onRoute: remember,
        submit: (values) {
          if (!active() || _prompt?.isCurrent != true) {
            throw const CommunityBackendException(
              CommunityIssue.stale,
              operation: 'review_submission',
            );
          }
          return submit(values, review.approval);
        },
        errorText: communityErrorText,
      );
      return result != null && visible() ? review.approval : null;
    } catch (error) {
      if (mounted && visible()) {
        notify(context, communityErrorText(context.l10n, error));
      }
      return null;
    } finally {
      if (connection == _connection) {
        _reviewing = false;
        _prompt = null;
      }
      owner?.removeListener(watch);
      reading?.removeListener(watch);
      lifecycle.dispose();
    }
  }

  Future<void> claimCommunityReward({
    required CommunityRepository repository,
    required bool Function() current,
    required ValueChanged<bool> busy,
    required ValueChanged<CommunityIssue> invalidate,
    required Future<void> Function() reload,
  }) async {
    if (!mounted || _claiming || _reviewing || !current()) return;
    final connection = _connection;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool sameAccount() => mounted && connection == _connection && current();
    bool visible() =>
        sameAccount() &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        owner?.sealed != true &&
        owner?.coverSession == session &&
        reading?.incognito != true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!visible()) return;
    final s = context.l10n;
    _claiming = true;
    setState(() => busy(true));
    try {
      final CommunityReviewApproval? review;
      try {
        review = await repository.reviewSubmission('check_in');
      } catch (error) {
        if (mounted && visible()) {
          notify(context, communityErrorText(s, error));
        }
        return;
      }
      if (!mounted || !visible()) return;
      if (review == null ||
          review.account.trim().isEmpty ||
          review.destination.trim().isEmpty ||
          review.approval.trim().isEmpty) {
        notify(context, s.communityInvalidResponse);
        return;
      }
      final DailyCheckinResult result;
      try {
        result = await repository.claimDailyCheckIn(approval: review.approval);
      } catch (error) {
        // A timeout can follow a committed check-in. Retire the old balance
        // and offer an explicit read, never a replay of the write.
        if (mounted && sameAccount()) {
          setState(() => invalidate(communityIssue(error)));
        }
        return;
      }
      if (!mounted || !sameAccount()) return;
      if (!visible()) {
        setState(() => invalidate(CommunityIssue.stale));
        return;
      }
      notify(context, context.l10n.dailyReward(result));
      await reload();
    } finally {
      if (mounted && connection == _connection) {
        _claiming = false;
        setState(() => busy(false));
      }
    }
  }
}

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
