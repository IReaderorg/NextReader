import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../community_services.dart';
import 'community_controls.dart';

Future<void> showDeveloperPortalPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, DeveloperPortalPage.new);

Future<void> showAdminToolsPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, AdminToolsPage.new);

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
  CommunityIssue? _error;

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
        plugins = await widget.repository.fetchDeveloperPlugins();
      }
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _plugins = plugins;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _profile = null;
        _plugins = const [];
        _error = communityIssue(err);
        _loading = false;
      });
    }
  }

  Future<void> _registerPlugin() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.communityRegisterTitle,
        s.communityConfirmRegister,
        action: s.communityRegister,
      );
      if (!mounted || !approved) return;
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
      notify(context, context.l10n.communityPluginRegistered);
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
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
            onPressed: _loading || _submitting ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? SingleChildScrollView(
              child: CommunityErrorPanel(
                title: l10n.developerPortal,
                issue: _error!,
                retry: _load,
              ),
            )
          : profile == null
          ? EmptyPanel(
              icon: Icons.lock_outline_rounded,
              title: l10n.communityLoginRequired,
              message: l10n.communityDeveloperAccount,
            )
          : !profile.hasDeveloperAccess
          ? EmptyPanel(
              icon: Icons.lock_outline_rounded,
              title: l10n.communityDeveloperAccess,
              message: l10n.communityDeveloperDenied(profile.email),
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
                        l10n.communityRegisterTitle,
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
                                readOnly: _submitting,
                                decoration: InputDecoration(
                                  labelText: l10n.communityPluginId,
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('dev-package-name'),
                                controller: _nameCtrl,
                                readOnly: _submitting,
                                decoration: InputDecoration(
                                  labelText: l10n.communityPluginName,
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('dev-package-version'),
                                controller: _versionCtrl,
                                readOnly: _submitting,
                                decoration: InputDecoration(
                                  labelText: l10n.communityVersion,
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                controller: _descCtrl,
                                readOnly: _submitting,
                                maxLines: 2,
                                decoration: InputDecoration(
                                  labelText: l10n.description,
                                ),
                              ),

                              const SizedBox(height: Space.md),
                              FilledButton.icon(
                                onPressed: _submitting ? null : _registerPlugin,
                                icon: const Icon(Icons.publish_rounded),
                                label: Text(l10n.communityRegister),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        l10n.communityMyPlugins,
                        icon: Icons.inventory_2_outlined,
                        count: _plugins.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_plugins.isEmpty)
                            ListTile(title: Text(l10n.communityNoneRegistered))
                          else
                            for (final plugin in _plugins)
                              ListTile(
                                leading: const Icon(Icons.extension_outlined),
                                title: Text(
                                  l10n.communityPluginVersion(
                                    plugin.pluginName,
                                    plugin.pluginVersion,
                                  ),
                                ),
                                subtitle: Text(
                                  l10n.communityPair(
                                    plugin.pluginId,
                                    plugin.monetizationType,
                                  ),
                                ),
                                trailing: Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    plugin.isPublished
                                        ? l10n.communityPublished
                                        : l10n.communityDraft,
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
  CommunityIssue? _error;
  CommunityIssue? _proofIssue;
  CommunityIssue? _artIssue;
  CommunityIssue? _userIssue;
  int _request = 0;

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
    final request = ++_request;
    final search = _userSearchCtrl.text;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      if (!mounted || request != _request) return;
      if (profile == null || !profile.isAdmin) {
        setState(() {
          _profile = profile;
          _pendingProofs = const [];
          _pendingArt = const [];
          _users = const [];
          _loading = false;
        });
        return;
      }
      CommunityIssue? proofIssue;
      CommunityIssue? artIssue;
      CommunityIssue? userIssue;
      List<PaymentProofItem> proofs = const [];
      List<CharacterArtItem> art = const [];
      List<AdminUserItem> users = const [];
      try {
        proofs = await widget.repository.fetchPendingPaymentProofs();
      } catch (error) {
        proofIssue = communityIssue(error);
      }
      if (!mounted || request != _request) return;
      try {
        art = await widget.repository.fetchPendingCharacterArt();
      } catch (error) {
        artIssue = communityIssue(error);
      }
      if (!mounted || request != _request) return;
      try {
        users = await widget.repository.fetchAdminUsers(search: search);
      } catch (error) {
        userIssue = communityIssue(error);
      }

      if (!mounted || request != _request) return;
      setState(() {
        _profile = profile;
        _pendingProofs = proofs;
        _pendingArt = art;
        _users = users;
        _proofIssue = proofIssue;
        _artIssue = artIssue;
        _userIssue = userIssue;
        _loading = false;
      });
    } catch (err) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = communityIssue(err);
        _profile = null;
        _pendingProofs = const [];
        _pendingArt = const [];
        _users = const [];
        _loading = false;
      });
    }
  }

  Future<void> _run(
    Future<void> Function() op,
    String Function(AppStrings) ok,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
      if (!mounted) return;
      notify(context, ok(context.l10n));
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _postAnnouncement() async {
    if (_busy) return;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.communityAnnouncement,
      s.communityConfirmAnnouncement,
      action: s.communityPost,
    );
    if (!mounted || !approved) return;
    await _run(() async {
      await widget.repository.postAnnouncement(
        title: _annTitleCtrl.text,
        body: _annBodyCtrl.text,
      );
      if (!mounted) return;
      _annTitleCtrl.clear();
      _annBodyCtrl.clear();
    }, (s) => s.communityPosted);
  }

  Future<void> _assignBadgeDialog(AdminUserItem user) async {
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.communityGiveBadge(
        user.username.isEmpty ? user.email : user.username,
      ),
      action: s.communityAssign,
      fields: [PromptField('admin-badge', s.communityBadgeId)],
      submit: (values) => widget.repository.adminAssignBadge(
        userId: user.id,
        badgeId: values.single,
      ),
      errorText: communityErrorText,
    );
    if (!mounted || result == null) return;
    notify(context, context.l10n.communityAssigned);
    await _load();
  }

  Widget _moderate({
    required String approve,
    required String reject,
    required Future<void> Function(ModerationStatus decision) review,
    required String Function(AppStrings s) approved,
    required String Function(AppStrings s) rejected,
  }) => Wrap(
    spacing: Space.xs,
    children: [
      IconButton(
        tooltip: approve,
        icon: const Icon(Icons.check_circle_outline_rounded),
        onPressed: _busy
            ? null
            : () => _run(() => review(ModerationStatus.approved), approved),
      ),
      IconButton(
        tooltip: reject,
        icon: const Icon(Icons.cancel_outlined),
        onPressed: _busy
            ? null
            : () => _run(() => review(ModerationStatus.rejected), rejected),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final colors = Theme.of(context).colorScheme;
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.communityAdminTools),
        actions: [
          IconButton(
            tooltip: s.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _busy ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? SingleChildScrollView(
              child: CommunityErrorPanel(
                title: s.syncConfigAdmin,
                issue: _error!,
                retry: _load,
              ),
            )
          : profile == null || !profile.isAdmin
          ? EmptyPanel(
              icon: Icons.admin_panel_settings_outlined,
              title: s.communityAdminAccess,
              message: profile == null
                  ? s.communityAdminAccount
                  : s.communityAdminDenied(profile.email),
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
                        s.communityPendingPayments,
                        icon: Icons.receipt_long_outlined,
                        count: _pendingProofs.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_proofIssue != null)
                            CommunityErrorPanel(
                              title: s.communityPendingPayments,
                              issue: _proofIssue!,
                              retry: _load,
                            )
                          else if (_pendingProofs.isEmpty)
                            ListTile(title: Text(s.communityNonePending))
                          else
                            for (final proof in _pendingProofs)
                              ListTile(
                                title: Text(
                                  s.communityProofInfo(
                                    proof.badgeId,
                                    proof.paymentMethod,
                                  ),
                                ),
                                subtitle: Text(
                                  s.communityTransactionInfo(
                                    proof.transactionId,
                                    proof.userId,
                                  ),
                                ),
                                trailing: _moderate(
                                  approve: s.communityApproveProof,
                                  reject: s.communityRejectProof,
                                  review: (decision) =>
                                      widget.repository.reviewPaymentProof(
                                        proofId: proof.id,
                                        decision: decision,
                                      ),
                                  approved: (s) => s.communityApprovedProof,
                                  rejected: (s) => s.communityRejectedProof,
                                ),
                              ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        s.communityPendingArt,
                        icon: Icons.palette_outlined,
                        count: _pendingArt.length,
                      ),
                      SettingsGroup(
                        children: [
                          if (_artIssue != null)
                            CommunityErrorPanel(
                              title: s.communityPendingArt,
                              issue: _artIssue!,
                              retry: _load,
                            )
                          else if (_pendingArt.isEmpty)
                            ListTile(title: Text(s.communityNoPendingArt))
                          else
                            for (final art in _pendingArt)
                              ListTile(
                                title: Text(art.characterName),
                                subtitle: Text(
                                  s.communityPair(
                                    art.bookTitle,
                                    art.submitterUsername.isEmpty
                                        ? s.communityReader
                                        : art.submitterUsername,
                                  ),
                                ),
                                trailing: _moderate(
                                  approve: s.communityApproveArt,
                                  reject: s.communityRejectArt,
                                  review: (decision) =>
                                      widget.repository.reviewCharacterArt(
                                        artId: art.id,
                                        decision: decision,
                                      ),
                                  approved: (s) =>
                                      s.communityApprovedArt(art.characterName),
                                  rejected: (s) =>
                                      s.communityRejectedArt(art.characterName),
                                ),
                              ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        s.communityAnnouncement,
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
                                key: const ValueKey('announcement-title'),
                                controller: _annTitleCtrl,
                                readOnly: _busy,
                                decoration: InputDecoration(
                                  labelText: s.communityAnnouncementTitle,
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              TextField(
                                key: const ValueKey('announcement-body'),
                                controller: _annBodyCtrl,
                                readOnly: _busy,
                                maxLines: 2,
                                decoration: InputDecoration(
                                  labelText: s.communityAnnouncementBody,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              FilledButton.tonal(
                                onPressed: _busy ? null : _postAnnouncement,
                                child: Text(s.communityPost),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        s.communityUsers,
                        icon: Icons.manage_accounts_outlined,
                        count: _users.length,
                      ),
                      TextField(
                        controller: _userSearchCtrl,
                        readOnly: _busy,
                        onSubmitted: _busy ? null : (_) => _load(),
                        decoration: InputDecoration(
                          hintText: s.communitySearchUsers,
                          suffixIcon: IconButton(
                            tooltip: s.search,
                            icon: const Icon(Icons.search_rounded),
                            onPressed: _busy ? null : _load,
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.sm),
                      SettingsGroup(
                        children: [
                          if (_userIssue != null)
                            CommunityErrorPanel(
                              title: s.communityUsers,
                              issue: _userIssue!,
                              retry: _load,
                            )
                          else if (_users.isEmpty)
                            ListTile(title: Text(s.communityNoUsers))
                          else
                            for (final u in _users)
                              ListTile(
                                title: Text(
                                  u.username.isEmpty ? u.email : u.username,
                                ),
                                subtitle: Text(switch ((
                                  u.isAdmin,
                                  u.isSupporter,
                                )) {
                                  (true, true) => s.communityAdminSupporter(
                                    u.email,
                                  ),
                                  (true, false) => s.communityAdminEmail(
                                    u.email,
                                  ),
                                  (false, true) => s.communitySupporterEmail(
                                    u.email,
                                  ),
                                  (false, false) => u.email,
                                }),
                                trailing: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _assignBadgeDialog(u),
                                  child: Text(s.communityAssignBadge),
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
