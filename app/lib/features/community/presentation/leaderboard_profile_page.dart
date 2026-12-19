import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../statistics/domain/statistics.dart';
import '../../statistics/reading_activity.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../../storage/storage_scope.dart';
import '../community_services.dart';

Future<void> showCloudProfilePage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        CloudProfilePage(repository: repository ?? communityRepository),
  ),
);

Future<void> showCommunityLeaderboardPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        CommunityLeaderboardPage(repository: repository ?? communityRepository),
  ),
);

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
  String? _error;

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
    });
    try {
      final services = context
          .getInheritedWidgetOfExactType<AppServicesScope>()
          ?.services;
      final sync = await (services?.syncConfig ?? syncConfigStore).load();
      CloudProfile? profile;
      List<RemoteAchievementItem> achievements = const [];
      if (sync.configured) {
        profile = await widget.repository.getCurrentProfile(
          forceRefresh: forceRefresh,
        );
        try {
          achievements = await widget.repository.fetchAchievements();
        } catch (_) {}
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
        _error = err.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'syncConfig.community';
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
        if (created == null) {
          notify(
            context,
            'Account created. Check your email for the Supabase confirmation link, then sign in.',
          );
          setState(() => _createAccountMode = false);
        } else {
          setState(() => _profile = created);
          notify(
            context,
            'Signed up and signed in as ${created.effectiveName}.',
          );
        }
      } else {
        final signed = await widget.repository.signIn(
          email: _emailCtrl.text,
          password: _passwordCtrl.text,
        );
        if (!mounted) return;
        setState(() => _profile = signed);
        notify(context, 'Signed in as ${signed.effectiveName}.');
      }
    } on CommunityBackendException catch (err) {
      if (mounted) setState(() => _error = err.message);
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
        notify(context, 'Password reset email requested via Supabase Auth.');
      }
    } on CommunityBackendException catch (err) {
      if (mounted) setState(() => _error = err.message);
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
            ? 'Achievements evaluated on Supabase (no new unlocks yet).'
            : 'Unlocked ${unlocked.length} achievement(s)!',
      );
      await _load(forceRefresh: true);
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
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
      setState(() => _profile = null);
      notify(context, 'Signed out of Supabase.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editProfile(CloudProfile profile) async {
    final usernameCtrl = TextEditingController(text: profile.username);
    final displayCtrl = TextEditingController(text: profile.displayName);
    final bioCtrl = TextEditingController(text: profile.bio);
    final walletCtrl = TextEditingController(text: profile.ethWalletAddress);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Edit Supabase Profile'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('profile-username'),
                controller: usernameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Username (min 3 chars)',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('profile-display-name'),
                controller: displayCtrl,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('profile-bio'),
                controller: bioCtrl,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Bio'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const ValueKey('profile-eth-wallet'),
                controller: walletCtrl,
                decoration: const InputDecoration(
                  labelText: 'Ethereum wallet (0x... optional)',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final updated = await widget.repository.updateProfile(
        username: usernameCtrl.text,
        displayName: displayCtrl.text,
        bio: bioCtrl.text,
        ethWalletAddress: walletCtrl.text,
      );
      if (!mounted) return;
      setState(() => _profile = updated);
      notify(context, 'Supabase profile updated.');
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      usernameCtrl.dispose();
      displayCtrl.dispose();
      bioCtrl.dispose();
      walletCtrl.dispose();
    }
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
              onPressed: _loading ? null : () => _load(forceRefresh: true),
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
                  child: !_syncConfig.configured
                      ? Padding(
                          padding: const EdgeInsets.all(Space.page),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const EmptyPanel(
                                icon: Icons.cloud_off_rounded,
                                title: 'Supabase not configured',
                                message: 'Configure your Supabase project URL and anon key in Sync & Cloud Backup to sign in.',
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: () async {
                                  await showSyncAndBackupConfig(context);
                                  if (mounted) await _load();
                                },
                                icon: const Icon(Icons.tune_rounded),
                                label: const Text('Configure Supabase'),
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
                                            ? 'Create Supabase Account'
                                            : 'Sign In to Supabase',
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
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        decoration: const InputDecoration(
                                          labelText: 'Email',
                                        ),
                                      ),
                                      const SizedBox(height: Space.sm),
                                      TextField(
                                        key: const ValueKey('auth-password'),
                                        controller: _passwordCtrl,
                                        obscureText: true,
                                        decoration: const InputDecoration(
                                          labelText: 'Password',
                                        ),
                                      ),
                                      if (_createAccountMode) ...[
                                        const SizedBox(height: Space.sm),
                                        TextField(
                                          key: const ValueKey('auth-username'),
                                          controller: _usernameCtrl,
                                          decoration: const InputDecoration(
                                            labelText: 'Username (optional)',
                                          ),
                                        ),
                                      ],
                                      if (_error != null) ...[
                                        const SizedBox(height: Space.sm),
                                        Text(
                                          context.l10n.syncCommunityFailure(
                                            _error!,
                                          ),
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(color: colors.error),
                                        ),
                                      ],
                                      const SizedBox(height: Space.md),
                                      FilledButton(
                                        key: const ValueKey('auth-submit'),
                                        onPressed: _busy ? null : _submitAuth,
                                        child: Text(
                                          _createAccountMode
                                              ? 'Create account'
                                              : 'Sign in',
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
                                                  ? 'Already have an account? Sign in'
                                                  : 'Need an account? Sign up',
                                            ),
                                          ),
                                          if (!_createAccountMode)
                                            TextButton(
                                              onPressed: _busy
                                                  ? null
                                                  : _sendReset,
                                              child: const Text(
                                                'Reset password',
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
                                              profile
                                                  .effectiveName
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
                                                  profile.effectiveName,
                                                  style: theme
                                                      .textTheme
                                                      .titleLarge
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                ),
                                                Text(
                                                  '${profile.email} · Lv.${profile.level} ${profile.levelTitle}',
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
                                            tooltip: 'Edit profile',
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
                                              '${profile.spiritStones} Spirit Stones',
                                            ),
                                          ),
                                          Chip(
                                            avatar: const Icon(
                                              Icons.bolt_outlined,
                                              size: 16,
                                            ),
                                            label: Text('${profile.xp} XP'),
                                          ),
                                          if (profile.isSupporter)
                                            const Chip(
                                              avatar: Icon(
                                                Icons
                                                    .volunteer_activism_outlined,
                                                size: 16,
                                              ),
                                              label: Text('Supporter'),
                                            ),
                                          if (profile.isAdmin)
                                            const Chip(
                                              avatar: Icon(
                                                Icons.verified_user_outlined,
                                                size: 16,
                                              ),
                                              label: Text('Admin'),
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
                                    const ListTile(
                                      title: Text('No badges earned yet'),
                                      subtitle: Text(
                                        'Badges awarded on Supabase appear here automatically.',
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
                                          '${badge.rarity} · ${badge.description}',
                                        ),
                                        trailing: badge.isPrimary
                                            ? const Chip(label: Text('Primary'))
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
                                  if (_achievements.isEmpty)
                                    const ListTile(
                                      title: Text('No achievements defined'),
                                      subtitle: Text(
                                        'Active rows in achievement_definitions appear here.',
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
                                          '${item.progress}/${item.threshold} · ${item.tier} · +${item.rewardXp} XP',
                                        ),
                                      ),
                                  ListTile(
                                    leading: const Icon(Icons.sync_rounded),
                                    title: const Text('Evaluate achievements'),
                                    subtitle: const Text(
                                      'Run evaluate_achievements RPC on Supabase',
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: _busy
                                          ? null
                                          : _evaluateAchievements,
                                      child: const Text('Evaluate'),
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

class _CommunityLeaderboardPageState extends State<CommunityLeaderboardPage> {
  LeaderboardKind _kind = LeaderboardKind.reading;
  List<LeaderboardEntry> _readingEntries = const [];
  List<DonationLeaderboardEntry> _donationEntries = const [];
  CloudProfile? _profile;
  bool _loading = true;
  bool _syncing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.getCurrentProfile();
      if (_kind == LeaderboardKind.reading) {
        final entries = await widget.repository.fetchReadingLeaderboard();
        if (!mounted) return;
        setState(() {
          _profile = profile;
          _readingEntries = entries;
          _loading = false;
        });
      } else {
        final entries = await widget.repository.fetchDonationLeaderboard();
        if (!mounted) return;
        setState(() {
          _profile = profile;
          _donationEntries = entries;
          _loading = false;
        });
      }
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'syncConfig.community';
        _loading = false;
      });
    }
  }

  Future<void> _syncMyStats() async {
    if (_syncing) return;
    final activity = StatisticsScope.of(context);
    setState(() => _syncing = true);
    try {
      ReadingStatistics? stats;
      if (activity != null) {
        stats = await activity.clock.readingStatistics(
          readingDay(DateTime.now()),
        );
      }
      await widget.repository.syncReadingStats(
        totalMinutes: (stats?.totalSeconds ?? 0) ~/ 60,
        totalChapters: stats?.chapters ?? 0,
        booksCompleted: stats?.books ?? 0,
        currentStreak: stats?.currentStreak ?? 0,
        longestStreak: stats?.longestStreak ?? 0,
      );
      if (!mounted) return;
      notify(context, 'Reading stats synced to Supabase leaderboard.');
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.leaderboard),
        actions: [
          if (_profile != null && _kind == LeaderboardKind.reading)
            IconButton(
              tooltip: 'Sync my stats',
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: _syncing ? null : _syncMyStats,
            ),
          IconButton(
            tooltip: 'Refresh',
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
                      ButtonSegment(value: k, label: Text(k.label)),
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
                  Column(
                    children: [
                      EmptyPanel(
                        icon: Icons.cloud_off_rounded,
                        title: 'Could not load leaderboard',
                        message: context.l10n.syncCommunityFailure(_error!),
                      ),
                      const SizedBox(height: Space.md),
                      Wrap(
                        spacing: Space.sm,
                        children: [
                          FilledButton.tonal(
                            onPressed: _load,
                            child: const Text('Retry'),
                          ),
                          OutlinedButton(
                            onPressed: () async {
                              await showSyncAndBackupConfig(context);
                              if (mounted) await _load();
                            },
                            child: const Text('Configure Supabase'),
                          ),
                        ],
                      ),
                    ],
                  )
                else if (_kind == LeaderboardKind.reading)
                  if (_readingEntries.isEmpty)
                    const EmptyPanel(
                      icon: Icons.leaderboard_outlined,
                      title: 'No leaderboard entries yet',
                      message: 'Sign in and sync your reading stats to appear on your Supabase leaderboard.',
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
                              child: Text('#${entry.rank}'),
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    entry.isCurrentUser
                                        ? '${entry.username} (You)'
                                        : entry.username,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: entry.isCurrentUser
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${entry.totalReadingTimeMinutes}m',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(
                              '${entry.totalChaptersRead} ch · ${entry.booksCompleted} books · ${entry.readingStreak}d streak'
                              '${entry.badgeType.isNotEmpty ? ' · ${entry.badgeType}' : ''}',
                            ),
                          ),
                      ],
                    )
                else if (_donationEntries.isEmpty)
                  const EmptyPanel(
                    icon: Icons.volunteer_activism_outlined,
                    title: 'No supporters ranked yet',
                    message: 'Approved supporter badges on Supabase appear on the donation leaderboard.',
                  )
                else
                  SettingsGroup(
                    children: [
                      for (final donor in _donationEntries)
                        ListTile(
                          tileColor: donor.isCurrentUser
                              ? colors.primaryContainer.withValues(alpha: .42)
                              : null,
                          leading: CircleAvatar(child: Text('#${donor.rank}')),
                          title: Text(
                            donor.isCurrentUser
                                ? '${donor.username} (You)'
                                : donor.username,
                          ),
                          subtitle: Text(
                            '${donor.badgeCount} badges'
                            '${donor.highestBadgeRarity.isNotEmpty ? ' · ${donor.highestBadgeRarity}' : ''}',
                          ),
                          trailing: Text(
                            '\$${donor.totalDonationAmount.toStringAsFixed(2)}',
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
