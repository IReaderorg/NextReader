import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Shelf and chapter options use one tab strip, scroll policy and action row.
/// The caller stages its own domain changes until Apply or Done.
class BookOptions extends StatelessWidget {
  const BookOptions({
    super.key,
    required this.filters,
    required this.sorting,
    required this.display,
    required this.onReset,
    required this.onApply,
    required this.applyLabel,
  });
  final List<Widget> filters, sorting, display;
  final VoidCallback? onReset, onApply;
  final String applyLabel;
  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return DefaultTabController(
      length: 3,
      animationDuration: reduced ? Duration.zero : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.sm,
              Space.lg,
              Space.sm,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: Space.pill,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                child: TabBar(
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicatorPadding: const EdgeInsets.symmetric(
                    vertical: Space.xs,
                  ),
                  splashBorderRadius: Space.pill,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  labelColor: colors.primary,
                  unselectedLabelColor: colors.onSurfaceVariant,
                  labelStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  unselectedLabelStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                  indicator: BoxDecoration(
                    color: colors.surface,
                    borderRadius: Space.pill,
                    boxShadow: [
                      BoxShadow(
                        color: colors.shadow.withValues(alpha: .08),
                        blurRadius: 6,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                  tabs: [
                    for (final label in [
                      strings.filter,
                      strings.sort,
                      strings.display,
                    ])
                      Tab(
                        height: Space.target,
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: TabBarView(
                physics: reduced ? const NeverScrollableScrollPhysics() : null,
                children: [
                  for (final (index, items) in [
                    filters,
                    sorting,
                    display,
                  ].indexed)
                    ListView(key: PageStorageKey(index), children: items),
                ],
              ),
            ),
          ),
          Padding(
            padding: Space.sheet,
            child: Wrap(
              spacing: Space.sm,
              alignment: WrapAlignment.end,
              children: [
                TextButton(onPressed: onReset, child: Text(strings.reset)),
                FilledButton(onPressed: onApply, child: Text(applyLabel)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class BookFilterTile extends StatelessWidget {
  const BookFilterTile({
    super.key,
    required this.title,
    required this.state,
    required this.onTap,
  });
  final String title;
  final bool? state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final (icon, label) = switch (state) {
      null => (
        Icons.check_box_outline_blank_rounded,
        strings.chapterFilterShowAll,
      ),
      true => (Icons.check_box_rounded, strings.chapterFilterOnly),
      false => (Icons.indeterminate_check_box_rounded, strings.hide),
    };
    return ListTile(
      title: Text(
        title,
        semanticsLabel: state == null ? '$title, $label' : title,
      ),
      subtitle: state == null ? null : Text(label),
      selected: state == true,
      trailing: Icon(
        icon,
        color: state == false ? Theme.of(context).colorScheme.error : null,
      ),
      onTap: onTap,
    );
  }
}

class BookChoiceTile extends StatelessWidget {
  const BookChoiceTile({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
  });
  final String title;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    selected: selected,
    trailing: Icon(
      selected ? Icons.radio_button_checked : Icons.radio_button_off,
    ),
    onTap: onTap,
  );
}
