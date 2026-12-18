import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../statistics/domain/statistics.dart';
import '../community_services.dart';
import 'developer_admin_page.dart';
import 'feature_store_page.dart';
import 'leaderboard_profile_page.dart';
import 'stories_gallery_page.dart';

Future<void> showCommunityHubPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        CommunityHubPage(repository: repository ?? communityRepository),
  ),
);

/// Unified IReader-style Community Hub linking Cloud Profiles, Leaderboards,
/// Stories, Character Art Gallery, Feature Store, Spirit Stones & Donations,
/// Developer Portal, and Admin & Moderation Tools.
class CommunityHubPage extends StatefulWidget {
  const CommunityHubPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<CommunityHubPage> createState() => _CommunityHubPageState();
}

class _CommunityHubPageState extends State<CommunityHubPage> {
  CommunityState? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final next = await widget.repository.load();
    if (mounted) setState(() => _state = next);
  }

  Future<void> _open(Future<void> Function() route) async {
    await route();
    if (mounted) await _load();
  }

  Future<void> _checkIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final next = await widget.repository.claimDailyCheckIn(
        readingDay(DateTime.now()),
      );
      if (!mounted) return;
      setState(() => _state = next);
      notify(context, 'Claimed +25 Spirit Stones.');
    } on CommunityAccessException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePreviewRole(CommunityRole current) async {
    final picked = await showDialog<CommunityRole>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Switch local role (testing)'),
        children: [
          for (final role in CommunityRole.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, role),
              child: Row(
                children: [
                  Icon(
                    role == current
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    size: 18,
                  ),
                  const SizedBox(width: Space.sm),
                  Text(role.label),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    final next = await widget.repository.setRole(picked, adminOverride: true);
    if (!mounted) return;
    setState(() => _state = next);
    notify(context, 'Switched local role to ${picked.label}.');
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Community Hub')),
      body: state == null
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
                                      radius: 26,
                                      backgroundColor: colors.primary,
                                      foregroundColor: colors.onPrimary,
                                      child: Text(
                                        state.profile.displayName
                                            .trim()
                                            .characters
                                            .first
                                            .toUpperCase(),
                                        style: theme.textTheme.titleLarge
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
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          Text(
                                            '${state.profile.handle} · ${state.profile.role.label} · ${state.spiritStones} Spirit Stones',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    FilledButton.tonal(
                                      onPressed: _busy ? null : _checkIn,
                                      child: const Text('Daily +25'),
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
                                      label: const Text('Cloud Profile'),
                                      onPressed: () => _open(
                                        () => showCloudProfilePage(
                                          context,
                                          repository: widget.repository,
                                        ),
                                      ),
                                    ),
                                    ActionChip(
                                      avatar: const Icon(
                                        Icons.badge_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        'Role: ${state.profile.role.label}',
                                      ),
                                      onPressed: () => _choosePreviewRole(
                                        state.profile.role,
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
                          'Community & discovery',
                          icon: Icons.groups_rounded,
                        ),
                        SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.leaderboard_outlined,
                              title: 'Online Leaderboards',
                              subtitle:
                                  'Weekly, monthly & all-time reading rankings',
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
                              subtitle:
                                  '${state.stories.length} stories · read & publish original chapters',
                              onTap: () => _open(
                                () => showCommunityStoriesPage(
                                  context,
                                  repository: widget.repository,
                                ),
                              ),
                            ),
                            ActionTile(
                              icon: Icons.palette_outlined,
                              title: 'Character Art Gallery',
                              subtitle:
                                  '${state.artItems.length} artworks · browse & upload character portraits',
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
                              title: 'Feature Store',
                              subtitle:
                                  'Themes, typography & audio packs · ${state.profile.entitlements.length} owned',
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
                              subtitle:
                                  '${state.spiritStones} Spirit Stones · daily rewards & supporter pledges',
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
                              title: 'Developer Portal',
                              subtitle:
                                  state.profile.role.canAccessDeveloperPortal
                                  ? 'WASM ABI v1 package validator & release queue'
                                  : 'Restricted · requires Developer or Admin role',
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
                              subtitle: state.profile.role.canModerateContent
                                  ? '${state.pendingModerationCount} pending review · entitlements & audit log'
                                  : 'Restricted · requires Moderator or Admin role',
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
