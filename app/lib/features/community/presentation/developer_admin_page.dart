import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../community_services.dart';

Future<void> showDeveloperPortalPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        DeveloperPortalPage(repository: repository ?? communityRepository),
  ),
);

Future<void> showAdminToolsPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        AdminToolsPage(repository: repository ?? communityRepository),
  ),
);

class DeveloperPortalPage extends StatefulWidget {
  const DeveloperPortalPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<DeveloperPortalPage> createState() => _DeveloperPortalPageState();
}

class _DeveloperPortalPageState extends State<DeveloperPortalPage> {
  final _pluginIdCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _versionCtrl = TextEditingController(text: '1.0.0');
  final _descCtrl = TextEditingController();

  CloudProfile? _profile;
  List<DeveloperPluginItem> _plugins = const [];
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pluginIdCtrl.dispose();
    _nameCtrl.dispose();
    _versionCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      List<DeveloperPluginItem> plugins = const [];
      if (profile != null && profile.hasDeveloperAccess) {
        try {
          plugins = await widget.repository.fetchDeveloperPlugins();
        } on CommunityBackendException catch (err) {
          _error = err.message;
        }
      }
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _plugins = plugins;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
        _loading = false;
      });
    }
  }

  Future<void> _registerPlugin() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.repository.registerDeveloperPlugin(
        pluginId: _pluginIdCtrl.text,
        pluginName: _nameCtrl.text,
        pluginVersion: _versionCtrl.text,
        description: _descCtrl.text,
      );
      if (!mounted) return;
      _pluginIdCtrl.clear();
      _nameCtrl.clear();
      _descCtrl.clear();
      notify(context, 'Plugin registered on Supabase developer_plugins.');
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final colors = Theme.of(context).colorScheme;

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.developerPortal),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : profile == null
          ? const EmptyPanel(
              icon: Icons.lock_outline_rounded,
              title: 'Sign in required',
              message: 'Sign in with a Supabase account that has a developer badge or admin privileges.',
            )
          : !profile.hasDeveloperAccess
          ? EmptyPanel(
              icon: Icons.lock_outline_rounded,
              title: 'Developer access required',
              message:
                  'Signed in as ${profile.email}. Developer Portal access is enforced by Supabase (requires an admin flag or developer/contributor badge).',
            )
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      const SectionHeader(
                        'Register plugin on Supabase',
                        icon: Icons.code_rounded,
                      ),
                      Material(
                        color: colors.surfaceContainerLow,
                        borderRadius: Space.card,
                        child: Padding(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                key: const ValueKey('dev-package-id'),
                                controller: _pluginIdCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Plugin ID (e.g. dev.reader.pack)',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('dev-package-name'),
                                controller: _nameCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Plugin display name',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('dev-package-version'),
                                controller: _versionCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Semantic version (e.g. 1.0.0)',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                controller: _descCtrl,
                                maxLines: 2,
                                decoration: const InputDecoration(
                                  labelText: 'Description',
                                ),
                              ),
                              if (_error != null) ...[
                                const SizedBox(height: Space.sm),
                                Text(
                                  context.l10n.syncCommunityFailure(_error!),
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(color: colors.error),
                                ),
                              ],
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: _submitting ? null : _registerPlugin,
                                icon: const Icon(Icons.publish_rounded),
                                label: const Text('Register plugin'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Your developer_plugins',
                        icon: Icons.inventory_2_outlined,
                        count: _plugins.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_plugins.isEmpty)
                            const ListTile(
                              title: Text('No plugins registered yet'),
                            )
                          else
                            for (final plugin in _plugins)
                              ListTile(
                                leading: const Icon(Icons.extension_outlined),
                                title: Text(
                                  '${plugin.pluginName} · v${plugin.pluginVersion}',
                                ),
                                subtitle: Text(
                                  '${plugin.pluginId} · ${plugin.monetizationType}',
                                ),
                                trailing: Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    plugin.isPublished ? 'Published' : 'Draft',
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

class AdminToolsPage extends StatefulWidget {
  const AdminToolsPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<AdminToolsPage> createState() => _AdminToolsPageState();
}

class _AdminToolsPageState extends State<AdminToolsPage> {
  final _userSearchCtrl = TextEditingController();
  final _annTitleCtrl = TextEditingController();
  final _annBodyCtrl = TextEditingController();

  CloudProfile? _profile;
  List<PaymentProofItem> _pendingProofs = const [];
  List<CharacterArtItem> _pendingArt = const [];
  List<AdminUserItem> _users = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _userSearchCtrl.dispose();
    _annTitleCtrl.dispose();
    _annBodyCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      if (profile == null || !profile.isAdmin) {
        if (!mounted) return;
        setState(() {
          _profile = profile;
          _loading = false;
        });
        return;
      }

      List<PaymentProofItem> proofs = const [];
      List<CharacterArtItem> art = const [];
      List<AdminUserItem> users = const [];
      try {
        proofs = await widget.repository.fetchPendingPaymentProofs();
      } catch (_) {}
      try {
        art = await widget.repository.fetchPendingCharacterArt();
      } catch (_) {}
      try {
        users = await widget.repository.fetchAdminUsers(
          search: _userSearchCtrl.text,
        );
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _profile = profile;
        _pendingProofs = proofs;
        _pendingArt = art;
        _users = users;
        _loading = false;
      });
    } on CommunityBackendException catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.message;
        _loading = false;
      });
    }
  }

  Future<void> _run(Future<void> Function() op, String ok) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
      if (!mounted) return;
      notify(context, ok);
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _assignBadgeDialog(AdminUserItem user) async {
    final badgeCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            'Assign badge to ${user.username.isEmpty ? user.email : user.username}',
          ),
          content: TextField(
            controller: badgeCtrl,
            decoration: const InputDecoration(labelText: 'Badge ID'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Assign'),
            ),
          ],
        ),
      );
      if (confirmed != true || badgeCtrl.text.trim().isEmpty || !mounted) {
        return;
      }
      await _run(
        () => widget.repository.adminAssignBadge(
          userId: user.id,
          badgeId: badgeCtrl.text.trim(),
        ),
        'Badge assigned via admin_assign_badge_to_user.',
      );
    } finally {
      badgeCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin & Moderation Tools'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? EmptyPanel(
              title: context.l10n.syncConfigAdmin,
              message: context.l10n.syncCommunityFailure(_error!),
            )
          : profile == null || !profile.isAdmin
          ? EmptyPanel(
              icon: Icons.admin_panel_settings_outlined,
              title: 'Supabase Admin privilege required',
              message: profile == null
                  ? 'Sign in with an account where public.users.is_admin = TRUE.'
                  : 'Signed in as ${profile.email}. Admin tools are verified server-side via Supabase is_user_admin().',
            )
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      SectionHeader(
                        'Pending payment proofs',
                        icon: Icons.receipt_long_outlined,
                        count: _pendingProofs.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_pendingProofs.isEmpty)
                            const ListTile(
                              title: Text('No pending payment proofs'),
                            )
                          else
                            for (final proof in _pendingProofs)
                              ListTile(
                                title: Text(
                                  'Badge: ${proof.badgeId} · ${proof.paymentMethod}',
                                ),
                                subtitle: Text(
                                  'Tx: ${proof.transactionId} · User: ${proof.userId}',
                                ),
                                trailing: Wrap(
                                  spacing: Space.xs,
                                  children: [
                                    IconButton(
                                      tooltip: 'Approve payment proof',
                                      icon: const Icon(
                                        Icons.check_circle_outline_rounded,
                                      ),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .reviewPaymentProof(
                                                    proofId: proof.id,
                                                    decision: ModerationStatus
                                                        .approved,
                                                  ),
                                              'Approved proof and granted badge.',
                                            ),
                                    ),
                                    IconButton(
                                      tooltip: 'Reject payment proof',
                                      icon: const Icon(Icons.cancel_outlined),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .reviewPaymentProof(
                                                    proofId: proof.id,
                                                    decision: ModerationStatus
                                                        .rejected,
                                                  ),
                                              'Rejected payment proof.',
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Pending character art',
                        icon: Icons.palette_outlined,
                        count: _pendingArt.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_pendingArt.isEmpty)
                            const ListTile(
                              title: Text('No pending character art'),
                            )
                          else
                            for (final art in _pendingArt)
                              ListTile(
                                title: Text(art.characterName),
                                subtitle: Text(
                                  '${art.bookTitle} · ${art.submitterUsername}',
                                ),
                                trailing: Wrap(
                                  spacing: Space.xs,
                                  children: [
                                    IconButton(
                                      tooltip: 'Approve art',
                                      icon: const Icon(
                                        Icons.check_circle_outline_rounded,
                                      ),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .reviewCharacterArt(
                                                    artId: art.id,
                                                    decision: ModerationStatus
                                                        .approved,
                                                  ),
                                              'Approved "${art.characterName}".',
                                            ),
                                    ),
                                    IconButton(
                                      tooltip: 'Reject art',
                                      icon: const Icon(Icons.cancel_outlined),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .reviewCharacterArt(
                                                    artId: art.id,
                                                    decision: ModerationStatus
                                                        .rejected,
                                                  ),
                                              'Rejected "${art.characterName}".',
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Post community announcement',
                        icon: Icons.campaign_outlined,
                      ),
                      Material(
                        color: colors.surfaceContainerLow,
                        borderRadius: Space.card,
                        child: Padding(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                controller: _annTitleCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Announcement title',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                controller: _annBodyCtrl,
                                maxLines: 2,
                                decoration: const InputDecoration(
                                  labelText: 'Announcement body',
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.tonal(
                                onPressed: _busy
                                    ? null
                                    : () => _run(() async {
                                        await widget.repository
                                            .postAnnouncement(
                                              title: _annTitleCtrl.text,
                                              body: _annBodyCtrl.text,
                                            );
                                        _annTitleCtrl.clear();
                                        _annBodyCtrl.clear();
                                      }, 'Announcement posted.'),
                                child: const Text('Publish announcement'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Users directory',
                        icon: Icons.manage_accounts_outlined,
                        count: _users.length,
                      ),
                      TextField(
                        controller: _userSearchCtrl,
                        onSubmitted: (_) => _load(),
                        decoration: InputDecoration(
                          hintText: 'Search users via admin_get_all_users…',
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.search_rounded),
                            onPressed: _load,
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.sm),
                      SettingsGroup(
                        children: [
                          if (_users.isEmpty)
                            const ListTile(title: Text('No users returned'))
                          else
                            for (final u in _users)
                              ListTile(
                                title: Text(
                                  u.username.isEmpty ? u.email : u.username,
                                ),
                                subtitle: Text(
                                  '${u.email}'
                                  '${u.isAdmin ? ' · Admin' : ''}'
                                  '${u.isSupporter ? ' · Supporter' : ''}',
                                ),
                                trailing: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _assignBadgeDialog(u),
                                  child: const Text('Assign badge'),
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
