import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';
import 'developer_admin_page.dart';
import 'feature_store_page.dart';
import 'leaderboard_profile_page.dart';
import 'stories_gallery_page.dart';

Future<void> showCommunityHubPage(
  BuildContext context, {
  CommunityRepository? repository,
}) {
  final resolved =
      repository ??
      AppServicesScope.maybeOf(context)?.community ??
      communityRepository;
  return Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => CommunityHubPage(repository: resolved)),
  );
}

/// Live IReader-compatible Community Hub backed strictly by real Supabase
/// endpoints, the official IReader GitHub plugin repository, and public
/// Discord guild presence — zero local demo or seeded rows.
class CommunityHubPage extends StatefulWidget {
  const CommunityHubPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityHubPage> createState() => _CommunityHubPageState();
}

class _CommunityHubPageState extends State<CommunityHubPage> {
  CommunityHubSnapshot? _snapshot;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final snap = await widget.repository.loadHubOverview();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _snapshot = CommunityHubSnapshot(
          supabaseConfigured: false,
          supabaseUrl: '',
          errorMessage: error is CommunityBackendException
              ? error.message
              : 'syncConfig.community',
        );
        _loading = false;
      });
    }
  }

  Future<void> _open(Future<void> Function() route) async {
    await route();
    if (mounted) await _load();
  }

  Future<void> _checkIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await widget.repository.claimDailyCheckIn();
      if (!mounted) return;
      if (result.alreadyClaimed) {
        notify(
          context,
          'Already checked in today (streak: day ${result.streakDay}).',
        );
      } else {
        notify(
          context,
          'Claimed +${result.reward} Spirit Stones (streak: day ${result.streakDay}).',
        );
      }
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final profile = snap?.profile;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.community),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading && snap == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      Space.sm,
                      Space.lg,
                      Space.xl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (snap != null && !snap.supabaseConfigured)
                          Material(
                            color: colors.secondaryContainer.withValues(
                              alpha: .55,
                            ),
                            borderRadius: Space.card,
                            child: Padding(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.cloud_off_rounded,
                                        color: colors.onSecondaryContainer,
                                      ),
                                      const SizedBox(width: Space.sm),
                                      Expanded(
                                        child: Text(
                                          'Supabase backend not configured',
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: Space.xs),
                                  Text(
                                    'Configure your IReader-compatible Supabase project URL and anon key (or paste local.properties / JSON) to load live profiles, leaderboards, stories, character art, and badges. The Feature Store and Discord live status work immediately without Supabase.',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSecondaryContainer,
                                    ),
                                  ),
                                  const SizedBox(height: Space.md),
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: FilledButton.icon(
                                      onPressed: () => _open(
                                        () => showSyncAndBackupConfig(context),
                                      ),
                                      icon: const Icon(Icons.tune_rounded),
                                      label: const Text('Configure Supabase'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          Material(
                            color: colors.primaryContainer.withValues(
                              alpha: .42,
                            ),
                            borderRadius: Space.card,
                            child: Padding(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 26,
                                        backgroundColor: colors.primary,
                                        foregroundColor: colors.onPrimary,
                                        child: profile == null
                                            ? const Icon(
                                                Icons.person_outline_rounded,
                                              )
                                            : Text(
                                                profile
                                                    .effectiveName
                                                    .characters
                                                    .first
                                                    .toUpperCase(),
                                                style: theme
                                                    .textTheme
                                                    .titleLarge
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
                                              profile?.effectiveName ??
                                                  'Sign in to Supabase',
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                            Text(
                                              profile == null
                                                  ? (snap?.supabaseUrl ?? '')
                                                  : 'Lv.${profile.level} ${profile.levelTitle} · ${profile.spiritStones} Spirit Stones'
                                                        '${profile.isAdmin ? ' · Admin' : ''}',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    color:
                                                        colors.onSurfaceVariant,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (profile != null)
                                        FilledButton.tonal(
                                          onPressed: _busy ? null : _checkIn,
                                          child: const Text('Check-in'),
                                        )
                                      else
                                        FilledButton(
                                          onPressed: () => _open(
                                            () => showCloudProfilePage(
                                              context,
                                              repository: widget.repository,
                                            ),
                                          ),
                                          child: Text(l10n.signIn),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: Space.sm),
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.xs,
                                    children: [
                                      ActionChip(
                                        avatar: const Icon(
                                          Icons.person_outline_rounded,
                                          size: 16,
                                        ),
                                        label: Text(
                                          profile == null
                                              ? l10n.signIn
                                              : l10n.profile,
                                        ),
                                        onPressed: () => _open(
                                          () => showCloudProfilePage(
                                            context,
                                            repository: widget.repository,
                                          ),
                                        ),
                                      ),
                                      ActionChip(
                                        avatar: const Icon(
                                          Icons.cloud_sync_outlined,
                                          size: 16,
                                        ),
                                        label: const Text('Supabase settings'),
                                        onPressed: () => _open(
                                          () =>
                                              showSyncAndBackupConfig(context),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (snap?.errorMessage != null) ...[
                                    const SizedBox(height: Space.sm),
                                    Text(
                                      context.l10n.syncCommunityFailure(
                                        snap!.errorMessage!,
                                      ),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(color: colors.error),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        if (snap?.discordStatus != null) ...[
                          const SizedBox(height: Space.md),
                          Material(
                            color: colors.surfaceContainerLow,
                            borderRadius: Space.card,
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: colors.tertiaryContainer,
                                foregroundColor: colors.onTertiaryContainer,
                                child: const Icon(Icons.forum_outlined),
                              ),
                              title: Text(snap!.discordStatus!.guildName),
                              subtitle: Text(
                                '${snap.discordStatus!.onlineCount} members online right now (live Discord widget)',
                              ),
                            ),
                          ),
                        ],
                        if (snap != null && snap.announcements.isNotEmpty) ...[
                          const SizedBox(height: Space.lg),
                          SectionHeader(
                            'Announcements',
                            icon: Icons.campaign_rounded,
                            count: snap.announcements.length,
                          ),
                          SettingsGroup(
                            children: [
                              for (final item in snap.announcements)
                                ListTile(
                                  leading: const Icon(
                                    Icons.notifications_active_outlined,
                                  ),
                                  title: Text(item.title),
                                  subtitle: item.body.isEmpty
                                      ? null
                                      : Text(item.body),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Community & discovery',
                          icon: Icons.groups_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.leaderboard_outlined,
                              title: 'Online Leaderboards',
                              subtitle:
                                  'Live Supabase reading & donation rankings',
                              onTap: () => _open(
                                () => showCommunityLeaderboardPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.auto_stories_outlined,
                              title: 'Community Stories',
                              subtitle: 'Browse & publish real community_books & chapters',
                              onTap: () => _open(
                                () => showCommunityStoriesPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.palette_outlined,
                              title: l10n.characterArtGallery,
                              subtitle: 'Live character_art submissions & community likes',
                              onTap: () => _open(
                                () => showCharacterArtGalleryPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Store & supporter economy',
                          icon: Icons.storefront_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.shopping_bag_outlined,
                              title: l10n.featureStore,
                              subtitle: 'Live official IReader plugin index & Supabase badges',
                              onTap: () => _open(
                                () => showFeatureStorePage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.diamond_outlined,
                              title: 'Spirit Stones & Donations',
                              subtitle: profile != null
                                  ? '${profile.spiritStones} Spirit Stones · server check-in & payment proofs'
                                  : 'Server-backed Spirit Stones ledger & IReader donations',
                              onTap: () => _open(
                                () => showSpiritStonesPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        const SectionHeader(
                          'Creator & moderation portals',
                          icon: Icons.admin_panel_settings_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.code_rounded,
                              title: l10n.developerPortal,
                              subtitle: profile?.hasDeveloperAccess == true
                                  ? 'Manage developer_plugins & releases on Supabase'
                                  : 'Restricted · requires server developer badge or admin account',
                              onTap: () => _open(
                                () => showDeveloperPortalPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.gavel_rounded,
                              title: 'Admin & Moderation Tools',
                              subtitle: profile?.isAdmin == true
                                  ? 'Review payment_proofs, character_art & users'
                                  : 'Restricted · requires Supabase is_user_admin privilege',
                              onTap: () => _open(
                                () => showAdminToolsPage(
                                  context,
                                  repository: widget.repository,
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
            ),
    );
  }
}
