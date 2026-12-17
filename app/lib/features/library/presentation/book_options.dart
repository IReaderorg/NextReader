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
    return DefaultTabController(
      length: 3,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.center,
            tabs: [
              Tab(text: strings.filter),
              Tab(text: strings.sort),
              Tab(text: strings.display),
            ],
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: TabBarView(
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
      title: Text(title),
      subtitle: Text(label),
      selected: state == true,
      leading: Icon(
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
    leading: Icon(
      selected ? Icons.radio_button_checked : Icons.radio_button_off,
    ),
    onTap: onTap,
  );
}
