import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';
import 'community_controls.dart';
import 'leaderboard_profile_page.dart';

Future<void> showFeatureStorePage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, FeatureStorePage.new);

Future<void> showSpiritStonesPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, SpiritStonesWalletPage.new);

class FeatureStorePage extends StatefulWidget {
  const FeatureStorePage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<FeatureStorePage> createState() => _FeatureStorePageState();
}

class _FeatureStorePageState extends State<FeatureStorePage> {
  List<FeaturePluginItem> _plugins = const [];
  List<BadgeCatalogItem> _badges = const [];
  CloudProfile? _profile;
  String? _selectedType;
  bool _loading = true;
  bool _busy = false;
  CommunityIssue? _pluginError;
  CommunityIssue? _badgeError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _pluginError = null;
    });
    List<FeaturePluginItem> plugins = const [];
    List<BadgeCatalogItem> badges = const [];
    CloudProfile? profile;
    CommunityIssue? pluginError;
    CommunityIssue? badgeError;

    try {
      plugins = await widget.repository.fetchOfficialPlugins();
    } catch (error) {
      pluginError = communityIssue(error);
    }
    if (!mounted) return;
    try {
      profile = await widget.repository.getCurrentProfile();
    } catch (error) {
      badgeError = communityIssue(error);
    }
    if (!mounted) return;
    try {
      badges = await widget.repository.fetchAvailableBadges();
    } catch (error) {
      badgeError = communityIssue(error);
    }

    if (!mounted) return;
    setState(() {
      _plugins = plugins;
      _badges = badges;
      _profile = profile;
      _pluginError = pluginError;
      _badgeError = badgeError;
      if (!plugins.any((p) => p.filterType == _selectedType)) {
        _selectedType = null;
      }
      _loading = false;
    });
  }

  Future<void> _redeemBadge(BadgeCatalogItem badge) async {
    final cost = badge.costSpiritStones ?? 0;
    if (_busy || cost <= 0) return;
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.communityRedeemAction,
        s.communityRedeem(badge.name, s.communityStones(cost)),
        action: s.communityRedeemAction,
      );
      if (!mounted || !approved) return;
      final balance = await widget.repository.redeemBadge(
        badgeId: badge.id,
        cost: cost,
      );

      if (!mounted) return;
      notify(
        context,
        context.l10n.communityUnlockedBadge(
          badge.name,
          context.l10n.communityStones(balance),
        ),
      );
      await _load();
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.communityFailure(err.issue));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final types = <String?>{
      null,
      for (final p in _plugins)
        if (p.filterType.isNotEmpty) p.filterType,
    };
    final filtered = _selectedType == null
        ? _plugins
        : _plugins.where((p) => p.filterType == _selectedType);
    final owned = {
      for (final badge in _profile?.badges ?? const <UserBadgeItem>[])
        badge.badgeId,
    };

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.featureStore),
        actions: [
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading || _busy ? null : _load,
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
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      SectionHeader(
                        l10n.communityPlugins,
                        icon: Icons.extension_rounded,
                        count: _plugins.length,
                      ),
                      if (_pluginError != null)
                        CommunityErrorPanel(
                          title: l10n.communityPluginsFailed,
                          issue: _pluginError!,
                          retry: _load,
                        )
                      else if (_plugins.isEmpty)
                        EmptyPanel(
                          icon: Icons.extension_off_outlined,
                          title: l10n.communityNoPlugins,
                          message: l10n.communityNoPluginsHint,
                        )
                      else ...[
                        Wrap(
                          spacing: Space.xs,
                          runSpacing: Space.xs,
                          children: [
                            for (final type in types)
                              ChoiceChip(
                                label: Text(type ?? l10n.all),
                                selected: _selectedType == type,
                                onSelected: (_) =>
                                    setState(() => _selectedType = type),
                              ),
                          ],
                        ),
                        const SizedBox(height: Space.md),
                        for (final plugin in filtered) ...[
                          Material(
                            color: colors.surfaceContainerLow,
                            borderRadius: Space.card,
                            child: Padding(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          plugin.name,
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                      Flexible(
                                        child: Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(
                                            plugin.kind,
                                            overflow: TextOverflow.ellipsis,
                                            maxLines: 1,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    plugin.platforms.isEmpty
                                        ? l10n.communityPluginBy(
                                            plugin.version,
                                            plugin.authorName,
                                          )
                                        : l10n.communityPluginDetails(
                                            plugin.version,
                                            plugin.authorName,
                                            plugin.platforms.join(', '),
                                          ),

                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (plugin.description.isNotEmpty) ...[
                                    const SizedBox(height: Space.sm),
                                    Text(plugin.description),
                                  ],
                                  const SizedBox(height: Space.md),
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.xs,
                                    alignment: WrapAlignment.spaceBetween,
                                    children: [
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(
                                          plugin.isFree
                                              ? l10n.communityFree
                                              : plugin.price == null
                                              ? plugin.monetizationType
                                              : l10n.communityPrice(
                                                  plugin.monetizationType,
                                                  plugin.price!.toStringAsFixed(
                                                    2,
                                                  ),
                                                  plugin.currency,
                                                ),
                                        ),
                                      ),

                                      if (plugin.downloadUrl.isNotEmpty)
                                        Tooltip(
                                          message: l10n.communityCopyPackage(
                                            plugin.name,
                                          ),
                                          child: FilledButton.tonalIcon(
                                            onPressed: () => copyText(
                                              context,
                                              plugin.downloadUrl,
                                              success: l10n
                                                  .communityPackageCopied(
                                                    plugin.name,
                                                  ),
                                            ),

                                            icon: const Icon(
                                              Icons.link_rounded,
                                              size: 16,
                                            ),
                                            label: Text(l10n.copyUrl),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.md),
                        ],
                      ],
                      if (_badgeError != null)
                        CommunityErrorPanel(
                          title: l10n.badgeStore,
                          issue: _badgeError!,
                          retry: _load,
                        ),
                      if (_badges.isNotEmpty) ...[
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          l10n.badgeStore,
                          icon: Icons.workspace_premium_rounded,
                          count: _badges.length,
                        ),
                        SettingsGroup(
                          children: [
                            for (final badge in _badges)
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
                                trailing: owned.contains(badge.id)
                                    ? Chip(label: Text(l10n.communityOwned))
                                    : badge.isCosmetic &&
                                          (badge.costSpiritStones ?? 0) > 0
                                    ? Tooltip(
                                        message: l10n.communityRedeem(
                                          badge.name,
                                          l10n.communityStones(
                                            badge.costSpiritStones!,
                                          ),
                                        ),
                                        child: FilledButton.tonalIcon(
                                          icon: const Icon(
                                            Icons.diamond_outlined,
                                            size: 16,
                                          ),
                                          onPressed: _busy || _profile == null
                                              ? null
                                              : () => _redeemBadge(badge),
                                          label: Text(
                                            l10n.formatNumber(
                                              badge.costSpiritStones!,
                                            ),
                                          ),
                                        ),
                                      )
                                    : badge.price != null
                                    ? Text(
                                        l10n.communityDollars(
                                          badge.price!.toStringAsFixed(2),
                                        ),
                                      )
                                    : Text(badge.kind),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class SpiritStonesWalletPage extends StatefulWidget {
  const SpiritStonesWalletPage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<SpiritStonesWalletPage> createState() => _SpiritStonesWalletPageState();
}

class _SpiritStonesWalletPageState extends State<SpiritStonesWalletPage> {
  CloudProfile? _profile;
  List<SpiritStoneTransaction> _transactions = const [];
  List<BadgeCatalogItem> _purchasableBadges = const [];
  bool _loading = true;
  bool _busy = false;
  CommunityIssue? _error;
  CommunityIssue? _transactionsIssue;
  CommunityIssue? _proofIssue;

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
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      if (!mounted) return;
      List<SpiritStoneTransaction> txns = const [];
      List<BadgeCatalogItem> badges = const [];
      CommunityIssue? transactionsIssue;
      CommunityIssue? proofIssue;
      if (profile != null) {
        try {
          txns = await widget.repository.fetchSpiritStoneTransactions();
        } catch (error) {
          transactionsIssue = communityIssue(error);
        }
        if (!mounted) return;
        try {
          final allBadges = await widget.repository.fetchAvailableBadges();
          badges = allBadges.where((b) => b.isPurchasable).toList();
        } catch (error) {
          proofIssue = communityIssue(error);
        }
      }
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _transactions = txns;
        _purchasableBadges = badges;
        _transactionsIssue = transactionsIssue;
        _proofIssue = proofIssue;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = communityIssue(err);
        _profile = null;
        _transactions = const [];
        _purchasableBadges = const [];
        _proofIssue = null;
        _transactionsIssue = null;
        _loading = false;
      });
    }
  }

  Future<void> _checkIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await claimCommunityReward(context, widget.repository, _load);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitProofDialog() async {
    final s = context.l10n;
    final result = await showInputPrompt(
      context,
      title: s.communityProofTitle,
      hint: s.communityProofAudience,
      action: s.communitySubmitProof,
      fields: [
        PromptField(
          'proof-badge',
          s.communityBadgeId,
          initial: _purchasableBadges.firstOrNull?.id ?? '',
        ),
        PromptField(
          'proof-method',
          s.communityPaymentMethod,
          hint: s.communityPaymentExample,
        ),
        PromptField('proof-transaction', s.communityTransactionId),
        PromptField(
          'proof-screenshot',
          s.communityProofUrl,
          keyboardType: TextInputType.url,
        ),
      ],
      submit: (values) => widget.repository.submitPaymentProof(
        badgeId: values[0],
        paymentMethod: values[1],
        transactionId: values[2],
        proofImageUrl: values[3],
      ),
      errorText: communityErrorText,
    );
    if (!mounted || result == null) return;
    notify(context, context.l10n.communityProofSubmitted);
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.communityWallet),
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
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      if (_error != null)
                        CommunityErrorPanel(
                          title: s.communityServerFailed,
                          issue: _error!,
                          retry: _load,
                        )
                      else if (profile == null)
                        Material(
                          color: colors.surfaceContainerLow,
                          borderRadius: Space.card,
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  s.communityWalletSignIn,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: Space.xs),
                                Text(
                                  s.communityWalletAccount,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: Space.md),
                                Wrap(
                                  spacing: Space.sm,
                                  runSpacing: Space.sm,
                                  children: [
                                    FilledButton(
                                      onPressed: () async {
                                        await showCloudProfilePage(
                                          context,
                                          repository: widget.repository,
                                        );
                                        if (mounted) await _load();
                                      },
                                      child: Text(s.signIn),
                                    ),

                                    FilledButton.tonal(
                                      onPressed: () async {
                                        await showSyncAndBackupConfig(context);
                                        if (mounted) await _load();
                                      },
                                      child: Text(s.communityConfigure),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        )
                      else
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
                                      child: const Icon(
                                        Icons.diamond_rounded,
                                        size: 26,
                                      ),
                                    ),
                                    const SizedBox(width: Space.md),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            s.communityStones(
                                              profile.spiritStones,
                                            ),
                                            style: theme.textTheme.headlineSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          Text(
                                            s.communityStreak(
                                              profile.checkinStreak,
                                            ),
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
                                const SizedBox(height: Space.md),
                                FilledButton.icon(
                                  onPressed: _busy ? null : _checkIn,
                                  icon: const Icon(Icons.bolt_rounded),
                                  label: Text(s.communityDailyReward),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: Space.lg),
                      SectionHeader(
                        s.communitySupport,
                        icon: Icons.volunteer_activism_rounded,
                      ),
                      SettingsGroup(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.open_in_new_rounded),
                            title: Text(s.communityDonationLink),
                            subtitle: Text(communityDonationUrl),
                            trailing: FilledButton.tonal(
                              onPressed: () => copyText(
                                context,
                                communityDonationUrl,
                                success: s.communityDonationCopied,
                              ),

                              child: Text(s.communityCopyLink),
                            ),
                          ),
                          if (_proofIssue != null)
                            ListTile(
                              title: Text(s.communityFailure(_proofIssue!)),
                            ),
                          ListTile(
                            leading: const Icon(Icons.receipt_long_outlined),
                            title: Text(s.communityProofTitle),
                            subtitle: Text(s.communityProofHint),
                            trailing: FilledButton.tonal(
                              onPressed: profile == null || _busy
                                  ? null
                                  : _submitProofDialog,
                              child: Text(s.communitySubmit),
                            ),
                          ),
                        ],
                      ),
                      if (profile != null) ...[
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          s.communityLedger,
                          icon: Icons.history_rounded,
                          count: _transactions.length,
                        ),
                        SettingsGroup(
                          children: [
                            if (_transactionsIssue != null)
                              CommunityErrorPanel(
                                title: s.communityLedger,
                                issue: _transactionsIssue!,
                                retry: _load,
                              )
                            else if (_transactions.isEmpty)
                              ListTile(title: Text(s.communityNoTransactions))
                            else
                              for (final tx in _transactions)
                                ListTile(
                                  leading: Icon(
                                    tx.amount >= 0
                                        ? Icons.add_circle_outline_rounded
                                        : Icons.remove_circle_outline_rounded,
                                    color: tx.amount >= 0
                                        ? colors.primary
                                        : colors.error,
                                  ),
                                  title: Text(
                                    tx.description.isNotEmpty
                                        ? tx.description
                                        : tx.kind,
                                  ),
                                  subtitle: tx.description.isEmpty
                                      ? null
                                      : Text(tx.kind),
                                  trailing: Text(
                                    tx.amount >= 0
                                        ? s.communityCredited(tx.amount)
                                        : s.formatNumber(tx.amount),
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      color: tx.amount >= 0
                                          ? colors.primary
                                          : colors.error,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
