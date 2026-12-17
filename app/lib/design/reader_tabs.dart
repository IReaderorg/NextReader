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
  });
  final TabController? controller;
  final List<Widget> tabs;
  final ValueChanged<int>? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TabBar(
      controller: controller,
      tabs: tabs,
      onTap: onTap,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      dividerColor: Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
      labelPadding: const EdgeInsets.symmetric(horizontal: Space.md),
      labelStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelStyle: theme.textTheme.labelLarge,
      indicatorSize: TabBarIndicatorSize.label,
      indicatorWeight: 3,
    );
  }
}
