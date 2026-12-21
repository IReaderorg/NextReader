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
        child: Row(children: [
          const Icon(Icons.diamond_rounded, size: 44, color: Color(0xffc48616)),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.communityYourBalance, style: theme.textTheme.titleMedium),
              Text(
                s.formatNumber(balance),
                style: theme.textTheme.headlineLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _TitleCatalog extends StatelessWidget {
  const _TitleCatalog();

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rare = (s.communityRare, const Color(0xff1687db));
    final epic = (s.communityEpic, const Color(0xff9c27b0));
    final legendary = (s.communityLegendary, const Color(0xffedb300));
    final common = (s.communityCommon, colors.secondary);
    // IReader's fixed ShopTitle catalog. The current spend_stones function
    // debits before it detects duplicate ownership, so these are price labels.
    final titles = [
      (s.communityBookworm, rare, 100),
      (s.communityNightOwl, rare, 150),
      (s.communitySpeedReader, epic, 300),
      (s.communityLegend, epic, 500),
      (s.communityDeity, legendary, 1000),
      (s.communityStreakMaster, rare, 200),
      (s.communityChapterHunter, common, 50),
      (s.communityGenreExplorer, common, 75),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.communityTitles, style: theme.textTheme.titleLarge),
        Text(s.communityTitlesReadOnly, style: theme.textTheme.bodyMedium),
        const SizedBox(height: Space.sm),
        for (final (name, (rarity, color), price) in titles)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.md),
            child: Row(children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: color.withValues(alpha: .13),
                child: Icon(Icons.star_rounded, color: color),
              ),
              const SizedBox(width: Space.md),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: theme.textTheme.titleMedium),
                  const SizedBox(height: Space.xs),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: .13),
                      borderRadius: BorderRadius.circular(Space.sm),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs),
                      child: Text(
                        rarity,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: Color.lerp(colors.onSurface, color, .38),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              )),
              const SizedBox(width: Space.sm),
              Semantics(
                label: s.communityStones(price),
                excludeSemantics: true,
                child: Chip(
                  avatar: const Icon(Icons.diamond_rounded, size: 15),
                  label: Text(s.formatNumber(price)),
                  side: BorderSide.none,
                  backgroundColor: colors.primaryContainer,
                ),
              ),
            ]),
          ),
      ],
    );
  }
}
