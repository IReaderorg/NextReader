part of 'feature_store_page.dart';

class _StoneBalance extends StatelessWidget {
  const _StoneBalance(this.balance);
  final int balance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: Space.card,
        gradient: LinearGradient(
          begin: AlignmentDirectional.centerStart,
          end: AlignmentDirectional.centerEnd,
          colors: [
            Color.alphaBlend(const Color(0x55ffb300), colors.surface),
            Color.alphaBlend(const Color(0x1fffb300), colors.surface),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Row(
          children: [
            const Icon(
              Icons.diamond_rounded,
              size: 44,
              color: Color(0xffc48616),
            ),
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.communityYourBalance,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    s.formatNumber(balance),
                    style: theme.textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _ShopTitle = ({String id, String name, String rarity, int? cost});

class _TitleCatalog extends StatelessWidget {
  const _TitleCatalog({
    required this.shelf,
    required this.balance,
    required this.issue,
    required this.retry,
    required this.onChoose,
  });
  final TitleShelf? shelf;
  final int balance;
  final CommunityIssue? issue;
  final VoidCallback? retry;
  final ValueChanged<_ShopTitle>? onChoose;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final owned = {
      for (final item in shelf?.owned ?? const <OwnedTitle>[]) item.id: item,
    };
    final scoped = shelf?.scope.isNotEmpty == true;
    final purchases = scoped && shelf?.purchaseEnabled == true;
    final catalog = <_ShopTitle>[
      (
        id: 'title_bookworm',
        name: s.communityBookworm,
        rarity: 'RARE',
        cost: 100,
      ),
      (
        id: 'title_night_owl',
        name: s.communityNightOwl,
        rarity: 'RARE',
        cost: 150,
      ),
      (
        id: 'title_speed_reader',
        name: s.communitySpeedReader,
        rarity: 'EPIC',
        cost: 300,
      ),
      (
        id: 'title_literary_legend',
        name: s.communityLegend,
        rarity: 'EPIC',
        cost: 500,
      ),
      (
        id: 'title_reading_deity',
        name: s.communityDeity,
        rarity: 'LEGENDARY',
        cost: 1000,
      ),
      (
        id: 'title_streak_master',
        name: s.communityStreakMaster,
        rarity: 'RARE',
        cost: 200,
      ),
      (
        id: 'title_chapter_hunter',
        name: s.communityChapterHunter,
        rarity: 'COMMON',
        cost: 50,
      ),
      (
        id: 'title_genre_explorer',
        name: s.communityGenreExplorer,
        rarity: 'COMMON',
        cost: 75,
      ),
    ];
    final products = {for (final item in catalog) item.id};
    final titles = [
      for (final item in owned.values)
        if (!products.contains(item.id))
          (id: item.id, name: item.name, rarity: item.rarity, cost: null),
      ...catalog,
    ];
    Widget row(_ShopTitle item) {
      final ownership = owned[item.id];
      final active = ownership?.active == true;
      final (rarity, color) = switch (item.rarity.toUpperCase()) {
        'RARE' => (s.communityRare, const Color(0xff1687db)),
        'EPIC' => (s.communityEpic, const Color(0xff9c27b0)),
        'LEGENDARY' => (s.communityLegendary, const Color(0xffedb300)),
        'COMMON' => (s.communityCommon, colors.secondary),
        _ => (item.rarity, colors.secondary),
      };
      final action = onChoose;
      Widget control() {
        if (ownership != null) {
          return OutlinedButton(
            key: ValueKey('equip-${item.id}'),
            onPressed: !scoped || action == null ? null : () => action(item),
            child: Text(active ? s.titleUnequip : s.titleEquip),
          );
        }
        final price = item.cost!;
        final amount = Text(
          s.formatNumber(price),
          semanticsLabel: s.communityStones(price),
        );
        const icon = Icon(Icons.diamond_rounded, size: 15);
        if (!purchases) {
          return Chip(
            avatar: icon,
            label: amount,
            side: BorderSide.none,
            backgroundColor: colors.primaryContainer,
          );
        }
        return FilledButton.tonalIcon(
          key: ValueKey('purchase-${item.id}'),
          onPressed: action == null || price > balance
              ? null
              : () => action(item),
          icon: icon,
          label: amount,
        );
      }

      final compact =
          MediaQuery.sizeOf(context).width < 380 ||
          MediaQuery.textScalerOf(context).scale(14) > 18;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.md),
        child: Row(
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: color.withValues(alpha: .13),
              child: Icon(
                active ? Icons.verified_rounded : Icons.star_rounded,
                color: color,
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: theme.textTheme.titleMedium),
                  const SizedBox(height: Space.xs),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: Space.sm,
                    children: [
                      if (rarity.isNotEmpty)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: .13),
                            borderRadius: BorderRadius.circular(Space.sm),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.sm,
                              vertical: Space.xs,
                            ),
                            child: Text(
                              rarity,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: Color.lerp(colors.onSurface, color, .38),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      if (ownership != null)
                        Text(
                          active ? s.titleEquipped : s.communityOwned,
                          style: theme.textTheme.labelMedium,
                        ),
                    ],
                  ),
                  if (compact) control(),
                ],
              ),
            ),
            if (!compact) ...[const SizedBox(width: Space.sm), control()],
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.communityTitles, style: theme.textTheme.titleLarge),
        if (issue case final failure?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.communityFailure(failure)),
            trailing: TextButton(onPressed: retry, child: Text(s.retry)),
          )
        else
          Text(
            purchases ? s.titleHint : s.titleReadOnly,
            style: theme.textTheme.bodyMedium,
          ),
        const SizedBox(height: Space.sm),
        for (final item in titles) row(item),
      ],
    );
  }
}
