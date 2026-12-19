import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../statistics/domain/statistics.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../../storage/storage_scope.dart';
import '../community_services.dart';
import 'community_controls.dart';

Future<void> showCloudProfilePage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CloudProfilePage.new);

Future<void> showCommunityLeaderboardPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, CommunityLeaderboardPage.new);

class CloudProfilePage extends StatefulWidget {
  const CloudProfilePage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CloudProfilePage> createState() => _CloudProfilePageState();
}

class _CloudProfilePageState extends State<CloudProfilePage> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();

  CloudProfile? _profile;
  List<RemoteAchievementItem> _achievements = const [];
  SyncConfig _syncConfig = const SyncConfig();
  bool _loading = true;
  bool _busy = false;
  bool _createAccountMode = false;
  CommunityIssue? _error;
  CommunityIssue? _achievementsIssue;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _usernameCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _achievementsIssue = null;
    });
    try {
      final services = context
          .getInheritedWidgetOfExactType<AppServicesScope>()
          ?.services;
      final sync = await (services?.syncConfig ?? syncConfigStore).load();
      if (!mounted) return;
      CloudProfile? profile;
      List<RemoteAchievementItem> achievements = const [];
      if (sync.configured) {
        profile = await widget.repository.getCurrentProfile(
          forceRefresh: forceRefresh,
        );
        if (!mounted) return;
        if (profile != null) {
          try {
            achievements = await widget.repository.fetchAchievements();
          } catch (error) {
            if (!mounted) return;
            _achievementsIssue = communityIssue(error);
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _syncConfig = sync;
        _profile = profile;
        _achievements = achievements;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.issue;
        _profile = null;
        _achievements = const [];
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = CommunityIssue.storage;
        _profile = null;
        _achievements = const [];
        _loading = false;
      });
    }
  }

  Future<void> _submitAuth() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_createAccountMode) {
        final created = await widget.repository.signUp(
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
          username: _usernameCtrl.text,
        );
        if (!mounted) return;
        _passwordCtrl.clear();
        if (created == null) {
          notify(context, context.l10n.communityAccountCreated);
          setState(() => _createAccountMode = false);
        } else {
          setState(() => _profile = created);
          notify(
            context,
            context.l10n.communitySignedUp(context.l10n.accountName(created)),
          );
        }
      } else {
        final signed = await widget.repository.signIn(
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
        );
        if (!mounted) return;
        _passwordCtrl.clear();
        setState(() => _profile = signed);
        notify(
          context,
          context.l10n.communitySignedIn(context.l10n.accountName(signed)),
        );
      }
      if (_profile != null) await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) setState(() => _error = err.issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendReset() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.sendPasswordReset(_emailCtrl.text);
      if (mounted) {
        notify(context, context.l10n.communityResetSent);
      }
    } on CommunityBackendException catch (err) {
      if (mounted) setState(() => _error = err.issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _evaluateAchievements() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final unlocked = await widget.repository.evaluateAchievements();
      if (!mounted) return;
      notify(
        context,
        unlocked.isEmpty
            ? context.l10n.communityNoUnlocks
            : context.l10n.communityUnlocked(unlocked.length),
      );
      await _load(forceRefresh: true);
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.repository.signOut();
      if (!mounted) return;
      _passwordCtrl.clear();
      setState(() {
        _profile = null;
        _achievements = const [];
        _achievementsIssue = null;
        _error = null;
      });
      notify(context, context.l10n.communitySignedOut);
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editProfile(CloudProfile profile) async {
    final s = context.l10n;
    late CloudProfile updated;
    final result = await showInputPrompt(
      context,
      title: s.communityEditProfile,
      hint: s.communityProfileAudience,
      action: s.save,
      fields: [
        PromptField(
          'profile-username',
          s.communityUsername,
          initial: profile.username,
        ),
        PromptField(
          'profile-display-name',
          s.communityDisplayName,
          initial: profile.displayName,
        ),
        PromptField(
          'profile-bio',
          s.communityBio,
          initial: profile.bio,
          lines: 2,
        ),
        PromptField(
          'profile-eth-wallet',
          s.communityEthWallet,
          initial: profile.ethWalletAddress,
        ),
      ],
      submit: (values) async {
        updated = await widget.repository.updateProfile(
          username: values[0],
          displayName: values[1],
          bio: values[2],
          ethWalletAddress: values[3],
        );
      },
      errorText: communityErrorText,
    );
    if (!mounted || result == null) return;
    setState(() => _profile = updated);
    notify(context, context.l10n.communityProfileSaved);
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.profile),
        actions: [
          if (_syncConfig.configured)
            IconButton(
              tooltip: l10n.refresh,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _loading || _busy
                  ? null
                  : () => _load(forceRefresh: true),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: !_syncConfig.configured && _error != null
                      ? SingleChildScrollView(
                          child: CommunityErrorPanel(
                            title: l10n.profile,
                            issue: _error!,
                            retry: _load,
                          ),
                        )
                      : !_syncConfig.configured
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              EmptyPanel(
                                icon: Icons.cloud_off_rounded,
                                title: l10n.communityBackendMissing,
                                message: l10n.communityProfileHint,
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: () async {
                                  await showSyncAndBackupConfig(context);
                                  if (mounted) await _load();
                                },
                                icon: const Icon(Icons.tune_rounded),
                                label: Text(l10n.communityConfigure),
                              ),
                            ],
                          ),
                        )
                      : profile == null
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Material(
                                color: colors.surfaceContainerLow,
                                borderRadius: Space.card,
                                child: Padding(
                                  padding: const EdgeInsets.all(Space.lg),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        _createAccountMode
                                            ? l10n.communityNewAccount
                                            : l10n.communitySignIn,
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        _syncConfig.authUrl ?? '',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                            ),
                                      ),
                                      const SizedBox(height: Space.md),
                                      TextField(
                                        key: const ValueKey('auth-email'),
                                        controller: _emailCtrl,
                                        readOnly: _busy,
                                        autocorrect: false,
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        decoration: InputDecoration(
                                          labelText: l10n.communityEmail,
                                        ),
                                      ),
                                      const SizedBox(height: Space.sm),
                                      TextField(
                                        key: const ValueKey('auth-password'),
                                        controller: _passwordCtrl,
                                        obscureText: true,
                                        autocorrect: false,
                                        enableSuggestions: false,
                                        readOnly: _busy,
                                        decoration: InputDecoration(
                                          labelText: l10n.password,
                                        ),
                                      ),
                                      if (_createAccountMode) ...[
                                        const SizedBox(height: Space.sm),
                                        TextField(
                                          key: const ValueKey('auth-username'),
                                          controller: _usernameCtrl,
                                          readOnly: _busy,
                                          decoration: InputDecoration(
                                            labelText:
                                                l10n.communityOptionalUsername,
                                          ),
                                        ),
                                      ],
                                      if (_error != null) ...[
                                        const SizedBox(height: Space.sm),
                                        Semantics(
                                          liveRegion: true,
                                          child: Text(
                                            l10n.communityFailure(_error!),

                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(color: colors.error),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: Space.md),
                                      FilledButton(
                                        key: const ValueKey('auth-submit'),
                                        onPressed: _busy ? null : _submitAuth,
                                        child: Text(
                                          _createAccountMode
                                              ? l10n.communityCreate
                                              : l10n.signIn,
                                        ),
                                      ),
                                      const SizedBox(height: Space.xs),
                                      Wrap(
                                        spacing: Space.sm,
                                        children: [
                                          TextButton(
                                            onPressed: _busy
                                                ? null
                                                : () => setState(() {
                                                    _createAccountMode =
                                                        !_createAccountMode;
                                                    _error = null;
                                                  }),
                                            child: Text(
                                              _createAccountMode
                                                  ? l10n.communityExistingAccount
                                                  : l10n.communityNeedAccount,
                                            ),
                                          ),
                                          if (!_createAccountMode)
                                            TextButton(
                                              onPressed: _busy
                                                  ? null
                                                  : _sendReset,
                                              child: Text(
                                                l10n.communityResetPassword,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Material(
                                color: colors.primaryContainer.withValues(
                                  alpha: .42,
                                ),
                                borderRadius: Space.card,
                                child: Padding(
                                  padding: const EdgeInsets.all(Space.lg),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          CircleAvatar(
                                            radius: 28,
                                            backgroundColor: colors.primary,
                                            foregroundColor: colors.onPrimary,
                                            child: Text(
                                              l10n
                                                  .accountName(profile)
                                                  .characters
                                                  .first
                                                  .toUpperCase(),
                                              style: theme
                                                  .textTheme
                                                  .headlineSmall
                                                  ?.copyWith(
                                                    color: colors.onPrimary,
                                                  ),
                                            ),
                                          ),
                                          const SizedBox(width: Space.md),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  l10n.accountName(profile),
                                                  style: theme
                                                      .textTheme
                                                      .titleLarge
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                ),
                                                Text(
                                                  l10n.communityPair(
                                                    profile.email,
                                                    l10n.accountLevel(profile),
                                                  ),
                                                  style: theme
                                                      .textTheme
                                                      .bodyMedium
                                                      ?.copyWith(
                                                        color: colors
                                                            .onSurfaceVariant,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          IconButton.filledTonal(
                                            tooltip: l10n.communityEditProfile,
                                            icon: const Icon(
                                              Icons.edit_outlined,
                                            ),
                                            onPressed: _busy
                                                ? null
                                                : () => _editProfile(profile),
                                          ),
                                        ],
                                      ),
                                      if (profile.bio.isNotEmpty) ...[
                                        const SizedBox(height: Space.md),
                                        Text(
                                          profile.bio,
                                          style: theme.textTheme.bodyMedium,
                                        ),
                                      ],
                                      const SizedBox(height: Space.md),
                                      Wrap(
                                        spacing: Space.xs,
                                        runSpacing: Space.xs,
                                        children: [
                                          Chip(
                                            avatar: const Icon(
                                              Icons.diamond_outlined,
                                              size: 16,
                                            ),
                                            label: Text(
                                              l10n.communityStones(
                                                profile.spiritStones,
                                              ),
                                            ),
                                          ),
                                          Chip(
                                            avatar: const Icon(
                                              Icons.bolt_outlined,
                                              size: 16,
                                            ),
                                            label: Text(
                                              l10n.communityXp(profile.xp),
                                            ),
                                          ),
                                          if (profile.isSupporter)
                                            Chip(
                                              avatar: const Icon(
                                                Icons
                                                    .volunteer_activism_outlined,
                                                size: 16,
                                              ),
                                              label: Text(
                                                l10n.communitySupporter,
                                              ),
                                            ),
                                          if (profile.isAdmin)
                                            Chip(
                                              avatar: const Icon(
                                                Icons.verified_user_outlined,
                                                size: 16,
                                              ),
                                              label: Text(l10n.communityAdmin),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: Space.lg),
                              SectionHeader(
                                l10n.badges,
                                icon: Icons.workspace_premium_outlined,
                                count: profile.badges.length,
                              ),
                              SettingsGroup(
                                children: [
                                  if (profile.badges.isEmpty)
                                    ListTile(
                                      title: Text(l10n.communityNoBadges),
                                      subtitle: Text(
                                        l10n.communityNoBadgesHint,
                                      ),
                                    )
                                  else
                                    for (final badge in profile.badges)
                                      ListTile(
                                        leading: const Icon(
                                          Icons.military_tech_outlined,
                                        ),
                                        title: Text(badge.name),
                                        subtitle: Text(
                                          l10n.communityPair(
                                            badge.rarity,
                                            badge.description,
                                          ),
                                        ),
                                        trailing: badge.isPrimary
                                            ? Chip(
                                                label: Text(
                                                  l10n.communityPrimary,
                                                ),
                                              )
                                            : null,
                                      ),
                                ],
                              ),
                              const SizedBox(height: Space.lg),
                              SectionHeader(
                                l10n.achievements,
                                icon: Icons.emoji_events_outlined,
                                count: _achievements.length,
                              ),
                              SettingsGroup(
                                children: [
                                  if (_achievementsIssue != null)
                                    ListTile(
                                      title: Text(
                                        l10n.communityFailure(
                                          _achievementsIssue!,
                                        ),
                                      ),
                                      trailing: IconButton(
                                        tooltip: l10n.retry,
                                        icon: const Icon(Icons.refresh_rounded),
                                        onPressed: _busy ? null : _load,
                                      ),
                                    )
                                  else if (_achievements.isEmpty)
                                    ListTile(
                                      title: Text(l10n.communityNoAchievements),
                                      subtitle: Text(
                                        l10n.communityNoAchievementsHint,
                                      ),
                                    )
                                  else
                                    for (final item in _achievements)
                                      ListTile(
                                        leading: Icon(
                                          item.isCompleted
                                              ? Icons.check_circle_rounded
                                              : Icons.radio_button_unchecked,
                                          color: item.isCompleted
                                              ? colors.primary
                                              : colors.onSurfaceVariant,
                                        ),
                                        title: Text(item.name),
                                        subtitle: Text(
                                          l10n.communityProgress(
                                            item.progress,
                                            item.threshold,
                                            item.tier,
                                            item.rewardXp,
                                          ),
                                        ),
                                      ),
                                  ListTile(
                                    leading: const Icon(Icons.sync_rounded),
                                    title: Text(
                                      l10n.communityEvaluateAchievements,
                                    ),
                                    subtitle: Text(l10n.communityEvaluateHint),
                                    onTap: _busy ? null : _evaluateAchievements,
                                    trailing: const Icon(
                                      Icons.chevron_right_rounded,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: Space.lg),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _signOut,
                                icon: const Icon(Icons.logout_rounded),
                                label: Text(l10n.signOut),
                              ),
                            ],
                          ),
                        ),
                ),
              ),
            ),
    );
  }
}

class CommunityLeaderboardPage extends StatefulWidget {
  const CommunityLeaderboardPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityLeaderboardPage> createState() =>
      _CommunityLeaderboardPageState();
}

String _rankName(AppStrings s, String username, bool current) {
  final name = username.isEmpty ? s.communityReader : username;
  return current ? s.communityYou(name) : name;
}

String _readingSummary(AppStrings s, LeaderboardEntry entry) {
  final summary = s.communityReadingStats(
    entry.totalChaptersRead,
    entry.booksCompleted,
    entry.readingStreak,
  );
  return entry.badgeType.isEmpty
      ? summary
      : s.communityPair(summary, entry.badgeType);
}

class _CommunityLeaderboardPageState extends State<CommunityLeaderboardPage> {
  LeaderboardKind _kind = LeaderboardKind.reading;
  List<LeaderboardEntry> _readingEntries = const [];
  List<DonationLeaderboardEntry> _donationEntries = const [];
  CloudProfile? _profile;
  bool _loading = true;
  bool _syncing = false;
  CommunityIssue? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    final kind = _kind;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      CloudProfile? profile;
      try {
        profile = await widget.repository.getCurrentProfile();
      } on CommunityBackendException {
        // Public rankings remain available when secure storage is locked.
      }
      if (!mounted || request != _request) return;
      if (kind == LeaderboardKind.reading) {
        final entries = await widget.repository.fetchReadingLeaderboard();
        if (!mounted || request != _request) return;
        setState(() {
          _profile = profile;
          _readingEntries = entries;
          _loading = false;
        });
      } else {
        final entries = await widget.repository.fetchDonationLeaderboard();
        if (!mounted || request != _request) return;
        setState(() {
          _profile = profile;
          _donationEntries = entries;
          _loading = false;
        });
      }
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _profile = null;
        _error = communityIssue(error);
        _loading = false;
      });
    }
  }

  Future<void> _syncMyStats() async {
    if (_syncing) return;
    final s = context.l10n;
    setState(() => _syncing = true);
    try {
      final approved = await confirmReaderAction(
        context,
        s.communitySyncStats,
        s.communityShareStats,
        action: s.communitySyncStats,
      );
      if (!mounted || !approved) return;
      await widget.repository.syncReadingStats(
        today: readingDay(DateTime.now()),
        approved: approved,
      );

      if (!mounted) return;
      notify(context, context.l10n.communityStatsSynced);
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.leaderboard),
        actions: [
          if (!_loading && _profile != null && _kind == LeaderboardKind.reading)
            IconButton(
              tooltip: s.communitySyncStats,
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: _syncing ? null : _syncMyStats,
            ),
          IconButton(
            tooltip: s.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                SegmentedButton<LeaderboardKind>(
                  segments: [
                    for (final k in LeaderboardKind.values)
                      ButtonSegment(
                        value: k,
                        label: Text(
                          k == LeaderboardKind.reading
                              ? s.reading
                              : s.communityDonations,
                        ),
                      ),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (next) {
                    setState(() => _kind = next.first);
                    _load();
                  },
                ),
                const SizedBox(height: Space.lg),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(Space.xl),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  CommunityErrorPanel(
                    title: s.communityRankingFailed,
                    issue: _error!,
                    retry: _load,
                  )
                else if (_kind == LeaderboardKind.reading)
                  if (_readingEntries.isEmpty)
                    EmptyPanel(
                      icon: Icons.leaderboard_outlined,
                      title: s.communityNoRanking,
                      message: s.communityNoRankingHint,
                    )
                  else
                    SettingsGroup(
                      children: [
                        for (final entry in _readingEntries)
                          ListTile(
                            tileColor: entry.isCurrentUser
                                ? colors.primaryContainer.withValues(alpha: .42)
                                : null,
                            leading: CircleAvatar(
                              backgroundColor: entry.rank == 1
                                  ? colors.primary
                                  : entry.isCurrentUser
                                  ? colors.secondary
                                  : colors.surfaceContainerHighest,
                              foregroundColor: entry.rank == 1
                                  ? colors.onPrimary
                                  : entry.isCurrentUser
                                  ? colors.onSecondary
                                  : colors.onSurface,
                              child: Text(s.communityRank(entry.rank)),
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _rankName(
                                      s,
                                      entry.username,
                                      entry.isCurrentUser,
                                    ),

                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: entry.isCurrentUser
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    s.communityMinutes(
                                      entry.totalReadingTimeMinutes,
                                    ),
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: colors.primary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(_readingSummary(s, entry)),
                          ),
                      ],
                    )
                else if (_donationEntries.isEmpty)
                  EmptyPanel(
                    icon: Icons.volunteer_activism_outlined,
                    title: s.communityNoDonors,
                    message: s.communityNoDonorsHint,
                  )
                else
                  SettingsGroup(
                    children: [
                      for (final donor in _donationEntries)
                        ListTile(
                          tileColor: donor.isCurrentUser
                              ? colors.primaryContainer.withValues(alpha: .42)
                              : null,
                          leading: CircleAvatar(
                            child: Text(s.communityRank(donor.rank)),
                          ),
                          title: Text(
                            _rankName(s, donor.username, donor.isCurrentUser),
                          ),
                          subtitle: Text(
                            donor.highestBadgeRarity.isEmpty
                                ? s.communityBadges(donor.badgeCount)
                                : s.communityPair(
                                    s.communityBadges(donor.badgeCount),
                                    donor.highestBadgeRarity,
                                  ),
                          ),
                          trailing: Text(
                            s.communityDollars(
                              donor.totalDonationAmount.toStringAsFixed(2),
                            ),
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
