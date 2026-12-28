import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// The same strip is used with a caller-owned controller on the library shelf
/// and an inherited DefaultTabController for independent browsing pages.
class ReaderTabs extends StatelessWidget {
  const ReaderTabs({
    super.key,
    this.controller,
    required this.tabs,
    this.onTap,
    this.fill = false,
  });
  final TabController? controller;
  final List<Widget> tabs;
  final ValueChanged<int>? onTap;

  /// Distribute fixed tab sets evenly across the bar when space allows.
  final bool fill;

  Widget _bar(BuildContext context, {required bool equal}) {
    final theme = Theme.of(context);
    return TabBar(
      controller: controller,
      tabs: tabs,
      onTap: onTap,
      isScrollable: !equal,
      tabAlignment: equal ? TabAlignment.fill : TabAlignment.start,
      dividerColor: Colors.transparent,
      padding: equal
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: Space.xs),
      labelPadding: EdgeInsets.symmetric(
        horizontal: equal ? Space.xs : Space.md,
      ),
      labelStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelStyle: theme.textTheme.labelLarge,
      indicatorSize: TabBarIndicatorSize.label,
      indicatorWeight: 3,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!fill) return _bar(context, equal: false);
    return LayoutBuilder(
      builder: (context, box) {
        final equal =
            tabs.isNotEmpty &&
            MediaQuery.textScalerOf(context).scale(14) <= 18 &&
            box.maxWidth >= tabs.length * 64;
        return _bar(context, equal: equal);
      },
    );
  }
}
