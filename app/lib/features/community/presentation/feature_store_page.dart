import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../../storage/storage_scope.dart';
import '../community_services.dart';

Future<void> showFeatureStorePage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        FeatureStorePage(repository: repository ?? communityRepository),
  ),
);

Future<void> showSpiritStonesPage(
  BuildContext context, {
  CommunityRepository? repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        SpiritStonesWalletPage(repository: repository ?? communityRepository),
  ),
);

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
  String _selectedType = 'All';
  bool _loading = true;
  bool _busy = false;
  String? _pluginError;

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
    String? pluginError;

    try {
      plugins = await widget.repository.fetchOfficialPlugins();
    } on CommunityBackendException catch (err) {
      pluginError = err.message;
    } catch (_) {
      pluginError = 'syncConfig.community';
    }

    try {
      profile = await widget.repository.getCurrentProfile();
    } catch (_) {}

    try {
      badges = await widget.repository.fetchAvailableBadges();
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _plugins = plugins;
      _badges = badges;
      _profile = profile;
      _pluginError = pluginError;
      _loading = false;
    });
  }

  Future<void> _redeemBadge(BadgeCatalogItem badge) async {
    final cost = badge.costSpiritStones ?? 0;
    if (_busy || cost <= 0) return;
    setState(() => _busy = true);
    try {
      final balance = await widget.repository.spendSpiritStones(
        itemType: 'BADGE',
        itemId: badge.id,
        cost: cost,
      );
      if (!mounted) return;
      notify(context, 'Unlocked ${badge.name}. Remaining balance: $balance.');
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final types = <String>{
      'All',
      for (final p in _plugins) p.type.toUpperCase(),
    };
    final filtered = _selectedType == 'All'
        ? _plugins
        : _plugins.where((p) => p.type.toUpperCase() == _selectedType).toList();

    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.featureStore),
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
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      SectionHeader(
                        'Official IReader plugin catalog',
                        icon: Icons.extension_rounded,
                        count: _plugins.length,
                      ),
                      if (_pluginError != null)
                        EmptyPanel(
                          icon: Icons.cloud_off_rounded,
                          title: 'Could not load plugin repository',
                          message: context.l10n.syncCommunityFailure(
                            _pluginError!,
                          ),
                        )
                      else if (_plugins.isEmpty)
                        const EmptyPanel(
                          icon: Icons.extension_off_outlined,
                          title: 'No plugins listed in repository',
                          message: 'The configured plugin index returned zero plugins.',
                        )
                      else ...[
                        Wrap(
                          spacing: Space.xs,
                          runSpacing: Space.xs,
                          children: [
                            for (final type in types)
                              ChoiceChip(
                                label: Text(type),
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
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(plugin.type),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'v${plugin.version} · by ${plugin.authorName}'
                                    '${plugin.platforms.isNotEmpty ? ' · ${plugin.platforms.join(', ')}' : ''}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (plugin.description.isNotEmpty) ...[
                                    const SizedBox(height: Space.sm),
                                    Text(plugin.description),
                                  ],
                                  const SizedBox(height: Space.md),
                                  Row(
                                    children: [
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(
                                          plugin.isFree
                                              ? 'FREE'
                                              : '${plugin.monetizationType} · ${plugin.price?.toStringAsFixed(2) ?? ''} ${plugin.currency}',
                                        ),
                                      ),
                                      const Spacer(),
                                      if (plugin.downloadUrl.isNotEmpty)
                                        FilledButton.tonalIcon(
                                          onPressed: () async {
                                            await Clipboard.setData(
                                              ClipboardData(
                                                text: plugin.downloadUrl,
                                              ),
                                            );
                                            if (context.mounted) {
                                              notify(
                                                context,
                                                'Copied plugin package URL for ${plugin.name}.',
                                              );
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.link_rounded,
                                            size: 16,
                                          ),
                                          label: Text(l10n.copyUrl),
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
                                  '${badge.rarity} · ${badge.description}',
                                ),
                                trailing: _profile?.ownsBadge(badge.id) == true
                                    ? const Chip(label: Text('Owned'))
                                    : badge.isCosmetic &&
                                          (badge.costSpiritStones ?? 0) > 0
                                    ? FilledButton.tonal(
                                        onPressed: _busy
                                            ? null
                                            : () => _redeemBadge(badge),
                                        child: Text(
                                          '${badge.costSpiritStones} Stones',
                                        ),
                                      )
                                    : badge.price != null
                                    ? Text(
                                        '\$${badge.price!.toStringAsFixed(2)}',
                                      )
                                    : Text(badge.type),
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
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      List<SpiritStoneTransaction> txns = const [];
      List<BadgeCatalogItem> badges = const [];
      if (profile != null) {
        try {
          txns = await widget.repository.fetchSpiritStoneTransactions();
        } catch (_) {}
      }
      try {
        final allBadges = await widget.repository.fetchAvailableBadges();
        badges = allBadges
            .where((b) => b.type.toUpperCase() == 'PURCHASABLE')
            .toList();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _transactions = txns;
        _purchasableBadges = badges;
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

  Future<void> _submitProofDialog() async {
    final badgeCtrl = TextEditingController(
      text: _purchasableBadges.isNotEmpty ? _purchasableBadges.first.id : '',
    );
    final txCtrl = TextEditingController();
    final methodCtrl = TextEditingController(text: 'PayPal / Crypto');
    final proofUrlCtrl = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Submit Badge Payment Proof'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: badgeCtrl,
                decoration: const InputDecoration(labelText: 'Badge ID'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: methodCtrl,
                decoration: const InputDecoration(labelText: 'Payment method'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: txCtrl,
                decoration: const InputDecoration(labelText: 'Transaction ID'),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: proofUrlCtrl,
                decoration: const InputDecoration(
                  labelText: 'Proof screenshot HTTPS URL (optional)',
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
              child: const Text('Submit proof'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await widget.repository.submitPaymentProof(
        badgeId: badgeCtrl.text,
        transactionId: txCtrl.text,
        paymentMethod: methodCtrl.text,
        proofImageUrl: proofUrlCtrl.text,
      );
      if (mounted) {
        notify(
          context,
          'Payment proof submitted to Supabase payment_proofs for admin review.',
        );
      }
    } on CommunityBackendException catch (err) {
      if (mounted) {
        notify(context, context.l10n.syncCommunityFailure(err.message));
      }
    } finally {
      badgeCtrl.dispose();
      txCtrl.dispose();
      methodCtrl.dispose();
      proofUrlCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Spirit Stones & Donations'),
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
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      if (_error != null)
                        EmptyPanel(
                          icon: Icons.cloud_off_rounded,
                          title: 'Could not reach Supabase',
                          message: context.l10n.syncCommunityFailure(_error!),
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
                                  'Sign in to view your Spirit Stones wallet',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: Space.xs),
                                Text(
                                  'Spirit Stones balances and daily check-in rewards are strictly server-authoritative on Supabase (public.users + checkin_daily RPC).',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: Space.md),
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: FilledButton.tonal(
                                    onPressed: () async {
                                      await showSyncAndBackupConfig(context);
                                      if (mounted) await _load();
                                    },
                                    child: const Text('Configure Supabase'),
                                  ),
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
                                            '${profile.spiritStones} Spirit Stones',
                                            style: theme.textTheme.headlineSmall
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          Text(
                                            'Check-in streak: ${profile.checkinStreak} day(s)',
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
                                  label: const Text('Claim daily check-in'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Support IReader & badge proofs',
                        icon: Icons.volunteer_activism_rounded,
                      ),
                      SettingsGroup(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.open_in_new_rounded),
                            title: const Text('Official donation link'),
                            subtitle: const Text(SyncConfig.defaultDonationUrl),
                            trailing: FilledButton.tonal(
                              onPressed: () async {
                                await Clipboard.setData(
                                  const ClipboardData(
                                    text: SyncConfig.defaultDonationUrl,
                                  ),
                                );
                                if (context.mounted) {
                                  notify(context, 'Donation link copied.');
                                }
                              },
                              child: const Text('Copy link'),
                            ),
                          ),
                          ListTile(
                            leading: const Icon(Icons.receipt_long_outlined),
                            title: const Text('Submit badge payment proof'),
                            subtitle: const Text(
                              'Submit transaction proof to Supabase payment_proofs for admin verification',
                            ),
                            trailing: FilledButton.tonal(
                              onPressed: profile == null
                                  ? null
                                  : _submitProofDialog,
                              child: const Text('Submit'),
                            ),
                          ),
                        ],
                      ),
                      if (profile != null) ...[
                        const SizedBox(height: Space.lg),
                        SectionHeader(
                          'Spirit Stones ledger',
                          icon: Icons.history_rounded,
                          count: _transactions.length,
                        ),
                        SettingsGroup(
                          children: [
                            if (_transactions.isEmpty)
                              const ListTile(
                                title: Text('No transactions recorded yet'),
                              )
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
                                        : tx.type,
                                  ),
                                  subtitle: Text(tx.type),
                                  trailing: Text(
                                    tx.amount >= 0
                                        ? '+${tx.amount}'
                                        : '${tx.amount}',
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
