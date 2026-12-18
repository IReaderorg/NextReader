import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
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
  CommunityState? _state;
  final _pkgCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _versionCtrl = TextEditingController(text: '1.0.0');
  final _shaCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pkgCtrl.dispose();
    _nameCtrl.dispose();
    _versionCtrl.dispose();
    _shaCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final next = await widget.repository.load();
    if (mounted) setState(() => _state = next);
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final next = await widget.repository.submitDeveloperPackage(
        packageId: _pkgCtrl.text,
        name: _nameCtrl.text,
        version: _versionCtrl.text,
        abiVersion: 1,
        sha256: _shaCtrl.text,
        notes: _notesCtrl.text,
      );
      if (!mounted) return;
      _pkgCtrl.clear();
      _nameCtrl.clear();
      _shaCtrl.clear();
      _notesCtrl.clear();
      setState(() => _state = next);
      notify(context, 'WASM ABI v1 submission queued for review.');
    } on CommunityAccessException catch (err) {
      if (mounted) notify(context, err.message);
    } on FormatException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Developer Portal')),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : !state.profile.role.canAccessDeveloperPortal
          ? EmptyPanel(
              icon: Icons.lock_outline_rounded,
              title: 'Developer role required',
              message:
                  'Your current role is ${state.profile.role.label}. Developer Portal tools require the Developer or Admin role.',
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
                        'WASM ABI v1 package submission',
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
                                controller: _pkgCtrl,
                                decoration: const InputDecoration(
                                  labelText:
                                      'Package ID (e.g. dev.reader.pack)',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('dev-package-name'),
                                controller: _nameCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Package display name',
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
                                key: const ValueKey('dev-package-sha'),
                                controller: _shaCtrl,
                                decoration: const InputDecoration(
                                  labelText: '64-hex SHA-256 digest',
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                controller: _notesCtrl,
                                maxLines: 2,
                                decoration: const InputDecoration(
                                  labelText: 'Release notes (optional)',
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: _submitting ? null : _submit,
                                icon: const Icon(Icons.publish_rounded),
                                label: const Text('Submit ABI v1 release'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Package submissions',
                        icon: Icons.inventory_2_outlined,
                        count: state.submissions.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (state.submissions.isEmpty)
                            const ListTile(
                              title: Text('No submissions yet'),
                              subtitle: Text(
                                'Validate and submit a WASM ABI v1 package manifest above.',
                              ),
                            )
                          else
                            for (final sub in state.submissions)
                              ListTile(
                                leading: const Icon(Icons.extension_outlined),
                                title: Text('${sub.name} · v${sub.version}'),
                                subtitle: Text(
                                  '${sub.packageId} · ABI v${sub.abiVersion} · ${sub.status.label}',
                                ),
                                trailing: Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    sub.status.label,
                                    style: theme.textTheme.labelSmall,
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

  Future<void> _run(Future<CommunityState> Function() op, String ok) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final next = await op();
      if (!mounted) return;
      setState(() => _state = next);
      notify(context, ok);
    } on CommunityAccessException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;

    return Scaffold(
      appBar: AppBar(title: const Text('Admin & Moderation Tools')),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : !state.profile.role.canModerateContent
          ? EmptyPanel(
              icon: Icons.admin_panel_settings_outlined,
              title: 'Moderator or Admin role required',
              message:
                  'Your current role is ${state.profile.role.label}. Moderation queues and admin controls require Moderator or Admin access.',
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
                        'Pending moderation queue',
                        icon: Icons.gavel_rounded,
                        count: state.pendingModerationCount,
                      ),
                      SettingsGroup(
                        children: [
                          if (state.pendingModerationCount == 0)
                            const ListTile(
                              leading: Icon(Icons.verified_outlined),
                              title: Text('Moderation queue is clear'),
                              subtitle: Text(
                                'All community stories, character art, and developer packages have been reviewed.',
                              ),
                            )
                          else ...[
                            for (final story in state.stories.where(
                              (s) => s.status == ModerationStatus.pending,
                            ))
                              ListTile(
                                leading: const Icon(
                                  Icons.auto_stories_outlined,
                                ),
                                title: Text('Story: ${story.title}'),
                                subtitle: Text(
                                  'By ${story.authorHandle} · ${story.genre}',
                                ),
                                trailing: Wrap(
                                  spacing: Space.xs,
                                  children: [
                                    IconButton(
                                      tooltip: 'Approve story',
                                      icon: const Icon(
                                        Icons.check_circle_outline_rounded,
                                      ),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .moderateStory(
                                                    storyId: story.id,
                                                    status: ModerationStatus
                                                        .approved,
                                                  ),
                                              'Approved "${story.title}".',
                                            ),
                                    ),
                                    IconButton(
                                      tooltip: 'Reject story',
                                      icon: const Icon(Icons.cancel_outlined),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .moderateStory(
                                                    storyId: story.id,
                                                    status: ModerationStatus
                                                        .rejected,
                                                  ),
                                              'Rejected "${story.title}".',
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            for (final art in state.artItems.where(
                              (a) => a.status == ModerationStatus.pending,
                            ))
                              ListTile(
                                leading: const Icon(Icons.palette_outlined),
                                title: Text('Art: ${art.characterName}'),
                                subtitle: Text(
                                  '${art.novelTitle} · ${art.artistHandle}',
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
                                              () =>
                                                  widget.repository.moderateArt(
                                                    artId: art.id,
                                                    status: ModerationStatus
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
                                              () =>
                                                  widget.repository.moderateArt(
                                                    artId: art.id,
                                                    status: ModerationStatus
                                                        .rejected,
                                                  ),
                                              'Rejected "${art.characterName}".',
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            for (final sub in state.submissions.where(
                              (d) => d.status == ModerationStatus.pending,
                            ))
                              ListTile(
                                leading: const Icon(Icons.extension_outlined),
                                title: Text(
                                  'Package: ${sub.name} v${sub.version}',
                                ),
                                subtitle: Text(
                                  '${sub.packageId} · ${sub.authorHandle}',
                                ),
                                trailing: Wrap(
                                  spacing: Space.xs,
                                  children: [
                                    IconButton(
                                      tooltip: 'Approve package',
                                      icon: const Icon(
                                        Icons.check_circle_outline_rounded,
                                      ),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .moderateSubmission(
                                                    submissionId: sub.id,
                                                    status: ModerationStatus
                                                        .approved,
                                                  ),
                                              'Approved ${sub.name}.',
                                            ),
                                    ),
                                    IconButton(
                                      tooltip: 'Reject package',
                                      icon: const Icon(Icons.cancel_outlined),
                                      onPressed: _busy
                                          ? null
                                          : () => _run(
                                              () => widget.repository
                                                  .moderateSubmission(
                                                    submissionId: sub.id,
                                                    status: ModerationStatus
                                                        .rejected,
                                                  ),
                                              'Rejected ${sub.name}.',
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Entitlement management',
                        icon: Icons.verified_user_outlined,
                      ),
                      SettingsGroup(
                        children: [
                          if (!state.profile.role.canManageRoles)
                            const ListTile(
                              leading: Icon(Icons.lock_outline_rounded),
                              title: Text('Admin role required'),
                              subtitle: Text(
                                'Moderators can review content, but only Admins can grant or revoke entitlements.',
                              ),
                            )
                          else
                            for (final item in communityFeatureCatalog)
                              SwitchListTile.adaptive(
                                title: Text(item.name),
                                subtitle: Text(item.id),
                                value: state.profile.hasEntitlement(item.id),
                                onChanged: _busy
                                    ? null
                                    : (grant) => _run(
                                        () => widget.repository
                                            .adminGrantEntitlement(
                                              featureId: item.id,
                                              grant: grant,
                                            ),
                                        grant
                                            ? 'Granted ${item.name}.'
                                            : 'Revoked ${item.name}.',
                                      ),
                              ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        'Moderation audit log',
                        icon: Icons.history_rounded,
                        count: state.auditLog.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (state.auditLog.isEmpty)
                            const ListTile(
                              title: Text('No moderation actions recorded yet'),
                            )
                          else
                            for (final entry in state.auditLog)
                              ListTile(
                                leading: const Icon(Icons.event_note_outlined),
                                title: Text(
                                  '${entry.action} · ${entry.targetLabel}',
                                ),
                                subtitle: Text(
                                  'By ${entry.actorHandle} (${entry.actorRole.label})',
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
