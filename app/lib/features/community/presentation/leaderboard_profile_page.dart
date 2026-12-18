import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../statistics/domain/reading_profile.dart';
import '../../statistics/domain/statistics.dart';
import '../../statistics/reading_activity.dart';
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
  CommunityState? _state;
  SyncConfig _syncConfig = const SyncConfig();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final state = await widget.repository.load();
    final sync = await syncConfigStore.load();
    if (!mounted) return;
    setState(() {
      _state = state;
      _syncConfig = sync;
    });
  }

  Future<void> _toggleSignIn(CloudProfile profile) async {
    setState(() => _saving = true);
    try {
      final next = await widget.repository.updateProfile(
        signedIn: !profile.signedIn,
      );
      if (!mounted) return;
      setState(() => _state = next);
      notify(
        context,
        next.profile.signedIn
            ? 'Signed in as ${next.profile.handle}.'
            : 'Signed out to offline local profile.',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editProfile(CloudProfile profile) async {
    final nameCtrl = TextEditingController(text: profile.displayName);
    final handleCtrl = TextEditingController(text: profile.handle);
    final bioCtrl = TextEditingController(text: profile.bio);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Edit Cloud Profile'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: handleCtrl,
                decoration: const InputDecoration(labelText: 'Handle (@name)'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: bioCtrl,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Bio'),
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
      final next = await widget.repository.updateProfile(
        displayName: nameCtrl.text,
        handle: handleCtrl.text,
        bio: bioCtrl.text,
      );
      if (!mounted) return;
      setState(() => _state = next);
      notify(context, 'Profile updated.');
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      nameCtrl.dispose();
      handleCtrl.dispose();
      bioCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Cloud Profile')),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Space.page),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Material(
                          color: colors.primaryContainer.withValues(alpha: .42),
                          borderRadius: Space.card,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 28,
                                      backgroundColor: colors.primary,
                                      foregroundColor: colors.onPrimary,
                                      child: Text(
                                        state.profile.displayName
                                            .trim()
                                            .characters
                                            .first
                                            .toUpperCase(),
                                        style: theme.textTheme.headlineSmall
                                            ?.copyWith(color: colors.onPrimary),
                                      ),
                                    ),
                                    const SizedBox(width: Space.md),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            state.profile.displayName,
                                            style: theme.textTheme.titleLarge
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          Text(
                                            '${state.profile.handle} · ${state.profile.role.label}',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton.filledTonal(
                                      tooltip: 'Edit profile',
                                      icon: const Icon(Icons.edit_outlined),
                                      onPressed: _saving
                                          ? null
                                          : () => _editProfile(state.profile),
                                    ),
                                  ],
                                ),
                                if (state.profile.bio.isNotEmpty) ...[
                                  const SizedBox(height: Space.md),
                                  Text(
                                    state.profile.bio,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ],
                                const SizedBox(height: Space.md),
                                Wrap(
                                  spacing: Space.xs,
                                  runSpacing: Space.xs,
                                  children: [
                                    Chip(
                                      avatar: Icon(
                                        state.profile.signedIn
                                            ? Icons.cloud_done_outlined
                                            : Icons.cloud_off_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        state.profile.signedIn
                                            ? (_syncConfig.hasSupabase
                                                  ? 'Supabase connected'
                                                  : 'Community session active')
                                            : 'Offline local profile',
                                      ),
                                    ),
                                    Chip(
                                      avatar: const Icon(
                                        Icons.diamond_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        '${state.spiritStones} Spirit Stones',
                                      ),
                                    ),
                                    if (state.profile.supporterTier.isNotEmpty)
                                      Chip(
                                        avatar: const Icon(
                                          Icons.volunteer_activism_outlined,
                                          size: 16,
                                        ),
                                        label: Text(
                                          state.profile.supporterTier,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Cloud session & sync',
                          icon: Icons.cloud_sync_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            SwitchListTile.adaptive(
                              secondary: const Icon(
                                Icons.person_outline_rounded,
                              ),
                              title: const Text('Cloud profile session'),
                              subtitle: Text(
                                _syncConfig.hasSupabase
                                    ? 'Linked to ${_syncConfig.supabaseUrl}'
                                    : 'Local persisted profile (configure Supabase in Sync & Cloud Backup for remote sync)',
                              ),
                              value: state.profile.signedIn,
                              onChanged: _saving
                                  ? null
                                  : (_) => _toggleSignIn(state.profile),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Active entitlements',
                          icon: Icons.verified_user_outlined,
                        ),
                        SettingsGroup(
                          children: [
                            if (state.profile.entitlements.isEmpty)
                              const ListTile(
                                title: Text('No unlocked entitlements yet'),
                                subtitle: Text(
                                  'Visit the Feature Store or Spirit Stones wallet to unlock packs.',
                                ),
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.all(Space.md),
                                child: Wrap(
                                  spacing: Space.xs,
                                  runSpacing: Space.xs,
                                  children: [
                                    for (final id
                                        in state.profile.entitlements.toList()
                                          ..sort())
                                      Chip(
                                        avatar: const Icon(
                                          Icons.check_circle_outline_rounded,
                                          size: 16,
                                        ),
                                        label: Text(id),
                                      ),
                                  ],
                                ),
                              ),
                          ],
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
  CommunityState? _state;
  ReadingStatistics? _stats;
  LeaderboardWindow _window = LeaderboardWindow.weekly;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_state == null) _load();
  }

  Future<void> _load() async {
    final activity = StatisticsScope.of(context);
    final community = await widget.repository.load();
    ReadingStatistics? stats;
    if (activity != null) {
      try {
        stats = await activity.clock.readingStatistics(
          readingDay(DateTime.now()),
        );
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _state = community;
      _stats = stats;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (state == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Community Leaderboards')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final stats = _stats;
    final userProfile = stats == null ? null : buildReadingProfile(stats);
    final userMinutes = switch (_window) {
      LeaderboardWindow.weekly => (stats?.weekSeconds ?? 0) ~/ 60,
      LeaderboardWindow.monthly => (stats?.monthSeconds ?? 0) ~/ 60,
      LeaderboardWindow.allTime => (stats?.totalSeconds ?? 0) ~/ 60,
    };
    final entries = buildCommunityLeaderboard(
      profile: state.profile,
      window: _window,
      userReadingMinutes: userMinutes,
      userChaptersRead: stats?.chapters ?? 0,
      userStreakDays: stats?.currentStreak ?? 0,
      userXp: userProfile?.xp ?? 0,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Community Leaderboards')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                SegmentedButton<LeaderboardWindow>(
                  segments: [
                    for (final w in LeaderboardWindow.values)
                      ButtonSegment(value: w, label: Text(w.label)),
                  ],
                  selected: {_window},
                  onSelectionChanged: (next) =>
                      setState(() => _window = next.first),
                ),
                const SizedBox(height: Space.lg),
                SettingsGroup(
                  children: [
                    for (final (i, entry) in entries.indexed)
                      ListTile(
                        tileColor: entry.isCurrentUser
                            ? colors.primaryContainer.withValues(alpha: .42)
                            : null,
                        leading: CircleAvatar(
                          backgroundColor: i == 0
                              ? colors.primary
                              : entry.isCurrentUser
                              ? colors.secondary
                              : colors.surfaceContainerHighest,
                          foregroundColor: i == 0
                              ? colors.onPrimary
                              : entry.isCurrentUser
                              ? colors.onSecondary
                              : colors.onSurface,
                          child: Text('#${i + 1}'),
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                entry.isCurrentUser
                                    ? '${entry.displayName} (You)'
                                    : entry.displayName,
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
                              '${entry.xp} XP',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(
                          '${entry.handle} · ${entry.role.label} · ${entry.readingMinutes}m · ${entry.chaptersRead} ch · ${entry.streakDays}d streak',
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
