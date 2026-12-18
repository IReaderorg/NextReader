import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../statistics/domain/statistics.dart';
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
  CommunityState? _state;
  FeatureCategory? _category;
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

  Future<void> _unlock(FeatureStoreItem item) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final next = await widget.repository.unlockFeature(item);
      if (!mounted) return;
      setState(() => _state = next);
      notify(context, 'Unlocked ${item.name}.');
    } on CommunityAccessException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Feature Store'),
        actions: [
          if (state != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: Space.md),
              child: Center(
                child: ActionChip(
                  avatar: const Icon(Icons.diamond_outlined, size: 16),
                  label: Text('${state.spiritStones}'),
                  onPressed: () async {
                    await showSpiritStonesPage(
                      context,
                      repository: widget.repository,
                    );
                    if (mounted) await _load();
                  },
                ),
              ),
            ),
        ],
      ),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
                    children: [
                      Material(
                        color: colors.primaryContainer.withValues(alpha: .42),
                        borderRadius: Space.card,
                        child: Padding(
                          padding: const EdgeInsets.all(Space.lg),
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: colors.primary,
                                foregroundColor: colors.onPrimary,
                                child: const Icon(Icons.diamond_rounded),
                              ),
                              const SizedBox(width: Space.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${state.spiritStones} Spirit Stones',
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    Text(
                                      'Role: ${state.profile.role.label} · ${state.profile.entitlements.length} unlocked',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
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
                        ),
                      ),
                      const SizedBox(height: Space.md),
                      Wrap(
                        spacing: Space.xs,
                        runSpacing: Space.xs,
                        children: [
                          ChoiceChip(
                            label: const Text('All'),
                            selected: _category == null,
                            onSelected: (_) => setState(() => _category = null),
                          ),
                          for (final cat in FeatureCategory.values)
                            ChoiceChip(
                              label: Text(cat.label),
                              selected: _category == cat,
                              onSelected: (_) =>
                                  setState(() => _category = cat),
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.md),
                      for (final item in communityFeatureCatalog.where(
                        (i) => _category == null || i.category == _category,
                      )) ...[
                        Builder(
                          builder: (context) {
                            final owned = state.profile.hasEntitlement(item.id);
                            final roleBlocked =
                                item.requiresRole != null &&
                                state.profile.role != item.requiresRole &&
                                state.profile.role != CommunityRole.admin;
                            return Material(
                              color: colors.surfaceContainerLow,
                              borderRadius: Space.card,
                              child: Padding(
                                padding: const EdgeInsets.all(Space.lg),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            item.name,
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                        ),
                                        Chip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(item.category.label),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      item.description,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: Space.md),
                                    Row(
                                      children: [
                                        Text(
                                          'v${item.version}'
                                          '${item.requiresRole != null ? ' · ${item.requiresRole!.label} only' : ''}',
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                        const Spacer(),
                                        if (owned)
                                          Chip(
                                            avatar: Icon(
                                              Icons.check_circle_rounded,
                                              size: 16,
                                              color: colors.primary,
                                            ),
                                            label: const Text('Owned'),
                                          )
                                        else if (roleBlocked)
                                          OutlinedButton.icon(
                                            onPressed: () => notify(
                                              context,
                                              'Requires the ${item.requiresRole!.label} or Admin role.',
                                            ),
                                            icon: const Icon(
                                              Icons.lock_outline_rounded,
                                              size: 16,
                                            ),
                                            label: Text(
                                              '${item.requiresRole!.label} role',
                                            ),
                                          )
                                        else
                                          FilledButton.icon(
                                            onPressed: _busy
                                                ? null
                                                : () => _unlock(item),
                                            icon: Icon(
                                              item.isFree
                                                  ? Icons.download_rounded
                                                  : Icons.diamond_outlined,
                                              size: 16,
                                            ),
                                            label: Text(
                                              item.isFree
                                                  ? 'Unlock free'
                                                  : '${item.costStones} Stones',
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: Space.md),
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

  Future<void> _donate(
    ({String id, String title, int stones, String badge, String summary}) tier,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final next = await widget.repository.donateSpiritStones(
        tierId: tier.id,
        badgeTitle: tier.badge,
        stones: tier.stones,
      );
      if (!mounted) return;
      setState(() => _state = next);
      notify(context, 'Thank you! Unlocked supporter tier: ${tier.badge}.');
    } on CommunityAccessException catch (err) {
      if (mounted) notify(context, err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Spirit Stones & Donations')),
      body: state == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(Space.page),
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
                                          '${state.spiritStones} Spirit Stones',
                                          style: theme.textTheme.headlineSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                        Text(
                                          state.profile.supporterTier.isEmpty
                                              ? 'Total pledged: ${state.totalDonatedStones} Stones'
                                              : '${state.profile.supporterTier} · ${state.totalDonatedStones} Stones pledged',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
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
                                label: const Text(
                                  'Claim daily check-in (+25 Spirit Stones)',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Supporter donations',
                        icon: Icons.volunteer_activism_rounded,
                      ),
                      SettingsGroup(
                        children: [
                          for (final tier in supporterDonationTiers)
                            ListTile(
                              leading: const Icon(
                                Icons.favorite_outline_rounded,
                              ),
                              title: Text(
                                '${tier.title} · ${tier.stones} Stones',
                              ),
                              subtitle: Text(tier.summary),
                              trailing: FilledButton.tonal(
                                onPressed: _busy ? null : () => _donate(tier),
                                child: Text(
                                  state.profile.hasEntitlement(tier.id)
                                      ? 'Pledge again'
                                      : 'Pledge',
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.lg),
                      const SectionHeader(
                        'Spirit Stones ledger',
                        icon: Icons.receipt_long_rounded,
                      ),
                      SettingsGroup(
                        children: [
                          if (state.transactions.isEmpty)
                            const ListTile(title: Text('No transactions yet'))
                          else
                            for (final tx in state.transactions)
                              ListTile(
                                leading: Icon(
                                  tx.delta >= 0
                                      ? Icons.add_circle_outline_rounded
                                      : Icons.remove_circle_outline_rounded,
                                  color: tx.delta >= 0
                                      ? colors.primary
                                      : colors.error,
                                ),
                                title: Text(tx.reason),
                                trailing: Text(
                                  tx.delta >= 0
                                      ? '+${tx.delta}'
                                      : '${tx.delta}',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: tx.delta >= 0
                                        ? colors.primary
                                        : colors.error,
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
