import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';
import '../project_links.dart';
import 'community_controls.dart';
import 'developer_admin_page.dart';
import 'feature_store_page.dart';
import 'leaderboard_profile_page.dart';
import 'stories_gallery_page.dart';

Future<void> showCommunityHubPage(
  BuildContext context, {
  CommunityRepository? repository,
  LibraryRepository? library,
}) => openCommunityPage(
  context,
  repository,
  ({required CommunityRepository repository}) =>
      CommunityHubPage(repository: repository, library: library),
);

/// Live profile, public catalogs and community actions.
class CommunityHubPage extends StatefulWidget {
  const CommunityHubPage({super.key, required this.repository, this.library});

  final CommunityRepository repository;
  final LibraryRepository? library;

  @override
  State<CommunityHubPage> createState() => _CommunityHubPageState();
}

class _CommunityHubPageState extends State<CommunityHubPage>
    with CommunitySubmissionPrompt<CommunityHubPage> {
  CommunityHubSnapshot? _snapshot;
  CommunityIssue? _loadIssue;
  bool _loading = true;
  bool _busy = false;
  bool _away = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CommunityHubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.repository, oldWidget.repository)) {
      invalidateCommunityPrompt();
      _snapshot = null;
      _busy = false;
      _away = false;
      _load();
    }
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _loadIssue = null;
    });
    try {
      final snap = await widget.repository.loadHubOverview();
      if (!mounted || request != _request) return;
      setState(() {
        _snapshot = snap;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _snapshot = null;
        _loadIssue = communityIssue(error);
        _loading = false;
      });
    }
  }

  Future<void> _open(Future<void> Function() route) async {
    if (_away || _busy || ModalRoute.isCurrentOf(context) != true) return;
    final repository = widget.repository;
    // A child route can sign out or change projects. Hide account details
    // before navigation so a back gesture cannot reveal the old balance.
    final request = ++_request;
    setState(() => _away = true);
    try {
      await route();
    } finally {
      if (mounted &&
          request == _request &&
          identical(repository, widget.repository)) {
        _away = false;
        _snapshot = null;
        await _load();
      }
    }
  }

  Future<void> _profile() => _open(
    () => showCloudProfilePage(
      context,
      library: widget.library,
      repository: widget.repository,
    ),
  );

  CloudProfile? get _activeProfile {
    final snap = _snapshot;
    if (_away ||
        _loading ||
        snap == null ||
        !snap.supabaseConfigured ||
        snap.originMismatch) {
      return null;
    }
    return switch (snap.issue) {
      CommunityIssue.signedOut ||
      CommunityIssue.credentials ||
      CommunityIssue.origin ||
      CommunityIssue.stale ||
      CommunityIssue.review ||
      CommunityIssue.unconfigured => null,
      _ => snap.profile,
    };
  }

  Future<void> _checkIn() async {
    final profile = _activeProfile;
    if (_busy || profile == null) return;
    final repository = widget.repository;
    final request = _request;
    await claimCommunityReward(
      repository: repository,
      current: () =>
          request == _request &&
          identical(repository, widget.repository) &&
          identical(profile, _activeProfile),
      busy: (value) => _busy = value,
      invalidate: (issue) {
        _snapshot = null;
        _loadIssue = issue;
      },
      reload: _load,
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final discord = snap?.discordStatus;
    final profile = _activeProfile;
    final accountIssue =
        _loadIssue ??
        (snap?.originMismatch == true
            ? CommunityIssue.origin
            : profile == null &&
                  snap?.issue != CommunityIssue.signedOut &&
                  snap?.issue != CommunityIssue.unconfigured
            ? snap?.issue
            : null);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compact =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(16) > 22;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.community),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _busy || _away ? null : _load,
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
                    key: const PageStorageKey('community-hub-scroll'),
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      Space.sm,
                      Space.lg,
                      Space.xl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_loading || _away)
                          LinearProgressIndicator(semanticsLabel: l10n.loading)
                        else if (accountIssue case final issue?) ...[
                          CommunityErrorPanel(
                            title: l10n.community,
                            issue: issue,
                            retry: _load,
                          ),
                          if (issue == CommunityIssue.credentials ||
                              issue == CommunityIssue.signedOut)
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _profile,
                              icon: const Icon(Icons.person_outline_rounded),
                              label: Text(l10n.signIn),
                            ),
                        ] else if (snap != null && !snap.supabaseConfigured)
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
                                          l10n.communityBackendMissing,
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
                                    l10n.communityBackendHint,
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
                                      label: Text(l10n.communityConfigure),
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
                                      if (!compact) ...[
                                        CircleAvatar(
                                          radius: 26,
                                          backgroundColor: colors.primary,
                                          foregroundColor: colors.onPrimary,
                                          child: profile == null
                                              ? const Icon(
                                                  Icons.person_outline_rounded,
                                                )
                                              : Text(
                                                  l10n
                                                      .accountName(profile)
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
                                      ],
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              profile == null
                                                  ? l10n.communitySignIn
                                                  : l10n.accountName(profile),

                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                            Text(
                                              profile == null
                                                  ? (snap?.supabaseUrl ?? '')
                                                  : l10n.accountSummary(
                                                      profile,
                                                    ),

                                              textDirection: profile == null
                                                  ? TextDirection.ltr
                                                  : null,
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    color:
                                                        colors.onSurfaceVariant,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: Space.sm),
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.xs,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      if (profile != null)
                                        FilledButton.tonal(
                                          onPressed: _busy ? null : _checkIn,
                                          child: Text(l10n.communityCheckIn),
                                        ),
                                      OutlinedButton.icon(
                                        icon: const Icon(
                                          Icons.person_outline_rounded,
                                          size: 16,
                                        ),
                                        label: Text(
                                          profile == null
                                              ? l10n.signIn
                                              : l10n.profile,
                                        ),
                                        onPressed: _busy ? null : _profile,
                                      ),
                                      OutlinedButton.icon(
                                        icon: const Icon(
                                          Icons.cloud_sync_outlined,
                                          size: 16,
                                        ),
                                        label: Text(l10n.communitySettings),
                                        onPressed: _busy
                                            ? null
                                            : () => _open(
                                                () => showSyncAndBackupConfig(
                                                  context,
                                                ),
                                              ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (snap?.issue case final issue?
                            when !_away &&
                                !_loading &&
                                issue != accountIssue) ...[
                          const SizedBox(height: Space.sm),
                          Text(
                            l10n.communityFailure(issue),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.error,
                            ),
                          ),
                        ],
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
                            title: Text(
                              discord == null || discord.guildName.isEmpty
                                  ? l10n.communityDiscord
                                  : discord.guildName,
                            ),
                            subtitle: Text(
                              discord == null
                                  ? l10n.aboutInvite
                                  : l10n.communityMembers(discord.onlineCount),
                            ),
                            trailing: const Icon(Icons.open_in_new_rounded),
                            onTap: () => showProjectLink(
                              context,
                              ProjectLink.discord,
                              invite: discord?.inviteUrl ?? '',
                            ),
                          ),
                        ),
                        if (snap != null && snap.announcements.isNotEmpty) ...[
                          const SizedBox(height: Space.lg),
                          SectionHeader(
                            l10n.communityAnnouncements,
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
                                  title: Text(
                                    item.title.isEmpty
                                        ? l10n.communityNotice
                                        : item.title,
                                  ),
                                  subtitle: item.body.isEmpty
                                      ? null
                                      : Text(item.body),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          l10n.communityDiscovery,
                          icon: Icons.groups_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.leaderboard_outlined,
                              title: l10n.communityRankings,
                              subtitle: l10n.communityRankingsHint,
                              onTap: () => _open(
                                () => showCommunityLeaderboardPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.auto_stories_outlined,
                              title: l10n.communityStories,
                              subtitle: l10n.communityStoriesHint,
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
                              subtitle: l10n.communityArtHint,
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
                        SectionHeader(
                          l10n.communityStoreSection,
                          icon: Icons.storefront_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.shopping_bag_outlined,
                              title: l10n.featureStore,
                              subtitle: l10n.communityStoreHint,
                              onTap: () => _open(
                                () => showFeatureStorePage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.diamond_outlined,
                              title: l10n.communityWallet,
                              subtitle: profile != null
                                  ? l10n.communityWalletBalance(
                                      l10n.communityStones(
                                        profile.spiritStones,
                                      ),
                                    )
                                  : l10n.communityWalletHint,
                              onTap: () => _open(
                                () => showSpiritStonesPage(
                                  context,
                                  repository: widget.repository,
                                  library: widget.library,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          l10n.communityPortals,
                          icon: Icons.admin_panel_settings_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.code_rounded,
                              title: l10n.developerPortal,
                              subtitle: profile?.hasDeveloperAccess == true
                                  ? l10n.communityDeveloperHint
                                  : l10n.communityDeveloperRestricted,
                              onTap: () => _open(
                                () => showDeveloperPortalPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.gavel_rounded,
                              title: l10n.communityAdminTools,
                              subtitle: profile?.isAdmin == true
                                  ? l10n.communityAdminHint
                                  : l10n.communityAdminRestricted,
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
