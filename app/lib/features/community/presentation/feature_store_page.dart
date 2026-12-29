import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../plugins/plugin_scope.dart';
import '../../plugins/presentation/plugins_page.dart';
import '../../security/security_controller.dart';
import '../../storage/presentation/sync_backup_page.dart';
import '../community_services.dart';
import 'community_controls.dart';

part 'spirit_stone_shop.dart';

Future<void> showFeatureStorePage(
  BuildContext context, {
  CommunityRepository? repository,
}) => openCommunityPage(context, repository, FeatureStorePage.new);

class FeatureStorePage extends StatefulWidget {
  const FeatureStorePage({super.key, required this.repository});

  final CommunityRepository repository;

  @override
  State<FeatureStorePage> createState() => _FeatureStorePageState();
}

enum _BadgeFilter { all, owned }

class _FeatureStorePageState extends State<FeatureStorePage>
    with CommunitySubmissionPrompt<FeatureStorePage> {
  List<FeaturePluginItem> _plugins = const [];
  List<BadgeCatalogItem> _badges = const [];
  List<FeaturePluginItem> _visiblePlugins = const [];
  List<BadgeCatalogItem> _visibleBadges = const [];
  Set<String> _types = const {};
  Set<String> _owned = const {};
  final _query = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  Timer? _debounce;
  String _search = '';
  _BadgeFilter? _badgeFilter;
  int _request = 0;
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

  @override
  void didUpdateWidget(FeatureStorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.repository, oldWidget.repository)) return;
    _query.clear();
    _selectedType = null;
    _badgeFilter = null;
    _profile = null;
    _busy = false;
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter() {
    _search = _query.text.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(_search);
    _visiblePlugins = _badgeFilter != null
        ? const []
        : _selectedType == null && _search.isEmpty
        ? _plugins
        : _plugins
              .where((plugin) {
                if (_selectedType != null &&
                    plugin.filterType != _selectedType) {
                  return false;
                }
                return _search.isEmpty ||
                    matches(plugin.name) ||
                    matches(plugin.authorName) ||
                    matches(plugin.kind) ||
                    matches(plugin.version) ||
                    plugin.platforms.any(matches) ||
                    plugin.tags.any(matches) ||
                    matches(plugin.description);
              })
              .toList(growable: false);
    _visibleBadges = _selectedType != null
        ? const []
        : _badgeFilter != _BadgeFilter.owned && _search.isEmpty
        ? _badges
        : _badges
              .where((badge) {
                if (_badgeFilter == _BadgeFilter.owned &&
                    !_owned.contains(badge.id)) {
                  return false;
                }
                return _search.isEmpty ||
                    matches(badge.name) ||
                    matches(badge.rarity) ||
                    matches(badge.kind) ||
                    matches(badge.description);
              })
              .toList(growable: false);
  }

  void _applyFilters() {
    _debounce?.cancel();
    if (!mounted || _loading) return;
    if (_scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
    setState(_filter);
  }

  void _typed(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty || _plugins.length + _badges.length < 80) {
      _applyFilters();
    } else {
      _debounce = Timer(const Duration(milliseconds: 200), _applyFilters);
    }
  }

  void _choose({String? type, _BadgeFilter? badges}) {
    _selectedType = type;
    _badgeFilter = badges;
    _applyFilters();
  }

  Future<void> _load() async {
    _debounce?.cancel();
    final request = ++_request;
    final repository = widget.repository;
    bool current() =>
        mounted &&
        request == _request &&
        identical(repository, widget.repository);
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
      plugins = await repository.fetchOfficialPlugins();
    } catch (error) {
      pluginError = communityIssue(error);
    }
    if (!current()) return;
    try {
      profile = await repository.getCurrentProfile(forceRefresh: true);
    } catch (error) {
      badgeError = communityIssue(error);
    }
    if (!current()) return;
    try {
      badges = await repository.fetchAvailableBadges();
    } catch (error) {
      badgeError = communityIssue(error);
    }

    if (!current()) return;
    setState(() {
      _plugins = plugins;
      _badges = badges;
      _types = {
        for (final p in plugins)
          if (p.filterType.isNotEmpty) p.filterType,
      };
      _owned = {
        for (final b in profile?.badges ?? const <UserBadgeItem>[]) b.badgeId,
      };
      if (badges.isEmpty ||
          profile?.id != _profile?.id ||
          plugins.isEmpty && _badgeFilter == _BadgeFilter.all ||
          _badgeFilter == _BadgeFilter.owned &&
              (profile == null || badgeError != null)) {
        _badgeFilter = null;
      }
      _profile = profile;
      _pluginError = pluginError;
      _badgeError = badgeError;
      if (!_types.contains(_selectedType)) _selectedType = null;
      _filter();
      _loading = false;
    });
  }

  bool _canRedeem(BadgeCatalogItem badge) {
    final profile = _profile;
    final cost = badge.costSpiritStones;
    return !_busy &&
        !_loading &&
        _badgeError == null &&
        profile != null &&
        badge.isAvailable &&
        badge.isCosmetic &&
        cost != null &&
        cost > 0 &&
        cost <= profile.spiritStones &&
        !_owned.contains(badge.id);
  }

  Future<void> _redeemBadge(BadgeCatalogItem badge) async {
    final cost = badge.costSpiritStones ?? 0;
    if (!_canRedeem(badge) || !_badges.contains(badge)) return;
    final request = _request;
    final repository = widget.repository;
    final profile = _profile;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        request == _request &&
        identical(repository, widget.repository) &&
        identical(profile, _profile);
    bool visible() =>
        current() &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!visible()) return;
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      final approval = await reviewCommunitySubmission(
        repository: repository,
        kind: 'badge',
        current: current,
        title: s.communityRedeemAction,
        hint: s.communityRedeem(badge.name, s.communityStones(cost)),
        action: s.communityRedeemAction,
      );
      if (approval == null || !visible()) return;
      final balance = await repository.redeemBadge(
        approval: approval,
        badgeId: badge.id,
        cost: cost,
      );

      if (!mounted || !current()) return;
      if (!visible()) {
        setState(() => _badgeError = CommunityIssue.stale);
        return;
      }
      notify(
        context,
        context.l10n.communityUnlockedBadge(
          badge.name,
          context.l10n.communityStones(balance),
        ),
      );
      await _load();
    } catch (error) {
      if (!mounted || !current()) return;
      // An interrupted response may follow a completed purchase. Require
      // a fresh balance and ownership list before another attempt.
      setState(() => _badgeError = communityIssue(error));
      if (visible()) notify(context, context.l10n.communityReviewBalance);
    } finally {
      if (mounted && identical(repository, widget.repository)) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _pluginCard(FeaturePluginItem plugin) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    return Material(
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
                    style: theme.textTheme.titleMedium?.copyWith(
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
                  ? l10n.communityPluginBy(plugin.version, plugin.authorName)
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
                            plugin.price!.toStringAsFixed(2),
                            plugin.currency,
                          ),
                  ),
                ),

                if (plugin.downloadUrl.isNotEmpty)
                  Tooltip(
                    message: l10n.communityCopyPackage(plugin.name),
                    child: FilledButton.tonalIcon(
                      onPressed: () => copyText(
                        context,
                        plugin.downloadUrl,
                        success: l10n.communityPackageCopied(plugin.name),
                      ),

                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: Text(l10n.copyUrl),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _badgeTile(BadgeCatalogItem badge) {
    final l10n = context.l10n;
    return ListTile(
      leading: const Icon(Icons.military_tech_outlined),
      title: Text(badge.name),
      subtitle: Text(l10n.communityPair(badge.rarity, badge.description)),
      trailing: _owned.contains(badge.id)
          ? Chip(label: Text(l10n.communityOwned))
          : badge.isCosmetic && (badge.costSpiritStones ?? 0) > 0
          ? Tooltip(
              message: l10n.communityRedeem(
                badge.name,
                l10n.communityStones(badge.costSpiritStones!),
              ),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.diamond_outlined, size: 16),
                onPressed: _canRedeem(badge) ? () => _redeemBadge(badge) : null,
                label: Text(l10n.formatNumber(badge.costSpiritStones!)),
              ),
            )
          : badge.price != null
          ? Text(l10n.communityDollars(badge.price!.toStringAsFixed(2)))
          : Text(badge.kind),
    );
  }

  Widget _filters(AppStrings s, int count) {
    final all = _selectedType == null && _badgeFilter == null;
    final hasBoth = _plugins.isNotEmpty && _badges.isNotEmpty;
    final showOwned =
        _profile != null && _badgeError == null && _badges.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _query,
          textInputAction: TextInputAction.search,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          onChanged: _typed,
          onSubmitted: (_) => _applyFilters(),
          decoration: InputDecoration(
            labelText: s.search,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _query,
              builder: (_, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: s.clearSearch,
                      onPressed: () {
                        _query.clear();
                        _applyFilters();
                      },
                      icon: const Icon(Icons.clear_rounded),
                    ),
            ),
          ),
        ),
        const SizedBox(height: Space.sm),
        if (_types.isNotEmpty || hasBoth || showOwned)
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: Text(s.all),
                selected: all,
                onSelected: (_) => _choose(),
              ),
              for (final type in _types)
                ChoiceChip(
                  label: Text(type),
                  selected: _selectedType == type,
                  onSelected: (_) => _choose(type: type),
                ),
              if (hasBoth)
                ChoiceChip(
                  label: Text(s.badgeStore),
                  selected: _badgeFilter == _BadgeFilter.all,
                  onSelected: (_) => _choose(badges: _BadgeFilter.all),
                ),
              if (showOwned)
                ChoiceChip(
                  label: Text(s.libraryCareOwnedBadges),
                  selected: _badgeFilter == _BadgeFilter.owned,
                  onSelected: (_) => _choose(badges: _BadgeFilter.owned),
                ),
              if (!all)
                TextButton(
                  onPressed: () {
                    _query.clear();
                    _choose();
                  },
                  child: Text(s.clearFilters),
                ),
            ],
          ),
        if (_search.isNotEmpty || !all)
          Semantics(
            liveRegion: true,
            child: Text(
              count == 0
                  ? s.noResultsFound
                  : s.libraryCareRuleMatches(
                      s.formatNumber(count),
                      s.formatNumber(_plugins.length + _badges.length),
                    ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final plugins = _visiblePlugins;
    final badges = _visibleBadges;
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.featureStore),
        actions: [
          if (PluginScope.controllerOf(context) case final plugins?)
            IconButton(
              tooltip: l10n.pluginTitle,
              icon: const Icon(Icons.extension_outlined),
              onPressed: () => showPlugins(context, plugins),
            ),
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
                  child: CustomScrollView(
                    controller: _scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.all(Space.page),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            if (_plugins.isNotEmpty || _badges.isNotEmpty)
                              SliverToBoxAdapter(
                                child: _filters(
                                  l10n,
                                  plugins.length + badges.length,
                                ),
                              ),
                            if (_pluginError case final error?)
                              SliverToBoxAdapter(
                                child: CommunityErrorPanel(
                                  title: l10n.communityPluginsFailed,
                                  issue: error,
                                  retry: _load,
                                ),
                              )
                            else if (_plugins.isEmpty && _badgeFilter == null)
                              SliverToBoxAdapter(
                                child: EmptyPanel(
                                  icon: Icons.extension_off_outlined,
                                  title: l10n.communityNoPlugins,
                                  message: l10n.communityNoPluginsHint,
                                ),
                              )
                            else if (plugins.isNotEmpty) ...[
                              SliverToBoxAdapter(
                                child: SectionHeader(
                                  l10n.communityPlugins,
                                  icon: Icons.extension_rounded,
                                  count: plugins.length,
                                ),
                              ),
                              SliverList.builder(
                                itemCount: plugins.length,
                                itemBuilder: (_, index) => Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: Space.md,
                                  ),
                                  child: _pluginCard(plugins[index]),
                                ),
                              ),
                            ],
                            if (_profile case final profile?)
                              SliverToBoxAdapter(
                                child: ListTile(
                                  leading: const Icon(Icons.diamond_outlined),
                                  title: Text(
                                    l10n.communityStones(profile.spiritStones),
                                  ),
                                  subtitle: Text(l10n.accountName(profile)),
                                ),
                              ),
                            if (_badgeError case final error?)
                              SliverToBoxAdapter(
                                child: CommunityErrorPanel(
                                  title: l10n.badgeStore,
                                  issue: error,
                                  retry: _load,
                                ),
                              ),
                            if (badges.isNotEmpty) ...[
                              SliverToBoxAdapter(
                                child: SectionHeader(
                                  l10n.badgeStore,
                                  icon: Icons.workspace_premium_rounded,
                                  count: badges.length,
                                ),
                              ),
                              SliverSettingsGroup(
                                itemCount: badges.length,
                                itemBuilder: (_, index) =>
                                    _badgeTile(badges[index]),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class SpiritStonesWalletPage extends StatefulWidget {
  const SpiritStonesWalletPage({
    super.key,
    required this.repository,
    required this.onSignIn,
  });

  final CommunityRepository repository;
  final Future<void> Function(BuildContext context) onSignIn;

  @override
  State<SpiritStonesWalletPage> createState() => _SpiritStonesWalletPageState();
}

class _SpiritStonesWalletPageState extends State<SpiritStonesWalletPage>
    with CommunitySubmissionPrompt<SpiritStonesWalletPage> {
  CloudProfile? _profile;
  TitleShelf? _titles;
  CommunityIssue? _titleIssue;
  int _request = 0;

  @override
  void didUpdateWidget(SpiritStonesWalletPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository)) {
      if (claimingCommunityReward) _busy = false;
      invalidateCommunityPrompt();
      _clearWallet(null);
      _load();
    }
  }

  List<SpiritStoneTransaction> _transactions = const [];
  List<BadgeCatalogItem> _purchasableBadges = const [];
  bool _loading = true;
  bool _busy = false;
  CommunityIssue? _error;
  CommunityIssue? _transactionsIssue;
  CommunityIssue? _proofIssue;

  void _clearWallet(CommunityIssue? issue) {
    _error = issue;
    _profile = null;
    _titles = null;
    _titleIssue = null;
    _transactions = const [];
    _purchasableBadges = const [];
    _transactionsIssue = null;
    _proofIssue = null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await widget.repository.getCurrentProfile(
        forceRefresh: true,
      );
      if (!mounted || request != _request) return;
      List<SpiritStoneTransaction> txns = const [];
      List<BadgeCatalogItem> badges = const [];
      CommunityIssue? transactionsIssue;
      CommunityIssue? proofIssue;
      TitleShelf? titles;
      CommunityIssue? titleIssue;
      if (profile != null) {
        if (widget.repository case TitleRepository repository) {
          try {
            titles = await repository.fetchTitles();
          } catch (error) {
            titleIssue = communityIssue(error);
          }
          if (!mounted || request != _request) return;
        }
        try {
          txns = await widget.repository.fetchSpiritStoneTransactions();
        } catch (error) {
          transactionsIssue = communityIssue(error);
        }
        if (!mounted || request != _request) return;
        try {
          final allBadges = await widget.repository.fetchAvailableBadges();
          badges = allBadges.where((b) => b.isPurchasable).toList();
        } catch (error) {
          proofIssue = communityIssue(error);
        }
      }
      if (!mounted || request != _request) return;
      setState(() {
        _profile = profile;
        _titles = titles;
        _titleIssue = titleIssue;
        _transactions = txns;
        _purchasableBadges = badges;
        _transactionsIssue = transactionsIssue;
        _proofIssue = proofIssue;
        _loading = false;
      });
    } catch (err) {
      if (!mounted || request != _request) return;
      setState(() {
        _clearWallet(communityIssue(err));
        _loading = false;
      });
    }
  }

  Future<void> _changeTitle(_ShopTitle item) async {
    final Object repository = widget.repository;
    final profile = _profile;
    final shelf = _titles;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    if (_busy ||
        _loading ||
        repository is! TitleRepository ||
        profile == null ||
        shelf == null ||
        shelf.scope.isEmpty) {
      return;
    }
    final request = _request;
    bool current() =>
        mounted &&
        request == _request &&
        identical(repository, widget.repository) &&
        ModalRoute.isCurrentOf(context) == true &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    final owned = shelf.owned.where((row) => row.id == item.id).firstOrNull;
    final price = item.cost ?? 0;
    if (owned == null &&
        (!shelf.purchaseEnabled ||
            price <= 0 ||
            price > profile.spiritStones)) {
      return;
    }
    setState(() => _busy = true);
    try {
      final s = context.l10n;
      if (owned == null) {
        final approved = await confirmReaderAction(
          context,
          s.communityRedeemAction,
          s.communityRedeem(item.name, s.communityStones(price)),
          action: s.communityRedeemAction,
        );
        if (!approved || !mounted || !current()) return;
      }
      try {
        if (owned != null) {
          await repository.equipTitle(
            scope: shelf.scope,
            titleId: owned.active ? null : owned.id,
          );
        } else {
          final balance = await repository.purchaseTitle(
            scope: shelf.scope,
            titleId: item.id,
            cost: price,
          );
          if (mounted && current()) {
            notify(
              context,
              s.communityUnlockedBadge(item.name, s.communityStones(balance)),
            );
          }
        }
      } catch (error) {
        if (mounted && current()) {
          notify(
            context,
            owned == null
                ? s.titleCheckBalance
                : s.communityFailure(communityIssue(error)),
          );
        }
      }
      // A transport failure can follow a committed change. Never replay a
      // write or offer another purchase against the previous snapshot.
      if (mounted && request == _request) {
        _titles = null;
        if (current()) {
          await _load();
        } else {
          setState(() {
            _profile = null;
            _transactions = const [];
            _purchasableBadges = const [];
            _error = CommunityIssue.stale;
          });
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkIn() async {
    final profile = _profile;
    if (_busy || _loading || profile == null) return;
    final request = _request;
    final repository = widget.repository;
    await claimCommunityReward(
      repository: repository,
      current: () =>
          request == _request &&
          identical(repository, widget.repository) &&
          identical(profile, _profile),
      busy: (value) => _busy = value,
      invalidate: _clearWallet,
      reload: _load,
    );
  }

  Future<void> _submitProofDialog() async {
    if (_busy || _loading || _profile == null) return;
    final request = _request;
    final profile = _profile;
    final repository = widget.repository;
    final s = context.l10n;
    setState(() => _busy = true);
    final result = await reviewCommunitySubmission(
      repository: repository,
      kind: 'proof',
      current: () =>
          request == _request &&
          identical(repository, widget.repository) &&
          identical(profile, _profile),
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
      submit: (values, approval) => repository.submitPaymentProof(
        approval: approval,
        badgeId: values[0],
        paymentMethod: values[1],
        transactionId: values[2],
        proofImageUrl: values[3],
      ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == null) return;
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
        title: Text(s.communityShop),
        centerTitle: false,
        actions: [
          if (profile != null)
            Chip(
              avatar: const Icon(Icons.diamond_outlined, size: 16),
              label: Text(s.formatNumber(profile.spiritStones)),
            ),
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
                    key: ValueKey(profile?.id),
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
                                        await widget.onSignIn(context);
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
                        _StoneBalance(profile.spiritStones),
                      const SizedBox(height: Space.lg),
                      _TitleCatalog(
                        shelf: _titles,
                        balance: profile?.spiritStones ?? 0,
                        issue: _titleIssue,
                        retry: _busy ? null : _load,
                        onChoose: _busy ? null : _changeTitle,
                      ),
                      if (profile != null) ...[
                        const SizedBox(height: Space.md),
                        SettingsGroup(
                          children: [
                            if (profile.checkedInToday())
                              ListTile(
                                leading: Icon(
                                  Icons.check_circle_rounded,
                                  color: colors.primary,
                                ),
                                title: Text(
                                  s.communityStreak(profile.checkinStreak),
                                ),
                                subtitle: Text(
                                  s.communityLastClaim(
                                    formatCommunityDate(
                                      context,
                                      profile.lastCheckinDate,
                                    ),
                                  ),
                                ),
                                trailing: const CheckedInBadge(),
                              )
                            else
                              ListTile(
                                leading: const Icon(
                                  Icons.local_fire_department,
                                ),
                                title: Text(s.communityDailyReward),
                                subtitle: Text(
                                  s.communityStreak(profile.checkinStreak),
                                ),
                                trailing: FilledButton(
                                  onPressed: _busy ? null : _checkIn,
                                  child: Text(s.communityCheckIn),
                                ),
                              ),
                            ActionTile(
                              icon: Icons.military_tech_outlined,
                              title: s.badgeStore,
                              onTap: _busy
                                  ? null
                                  : () async {
                                      await showFeatureStorePage(
                                        context,
                                        repository: widget.repository,
                                      );
                                      if (mounted) await _load();
                                    },
                            ),
                          ],
                        ),
                      ],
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
