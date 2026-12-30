import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';

/// Source rows can sit in a narrower pane than the window. Keep the package
/// identity readable and move the entire action group below it when needed.
class SourcePackageTile extends StatelessWidget {
  const SourcePackageTile({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.action,
    this.actionWidth,
    required this.onTap,
    this.onLongPress,
  });

  final Widget leading, title, subtitle;
  final Widget? action;

  /// Known width for icon and switch groups. Text actions vary by locale.
  final double? actionWidth;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final compact = MediaQuery.sizeOf(context).width < Space.tablet;
      final font = MediaQuery.textScalerOf(context).scale(14);
      final gap = !compact
          ? Space.md
          : actionWidth == null
          ? Space.sm
          : Space.xs;
      // Leave room for the badge, both gaps and a readable name. Never
      // shrink the pin, switch, remove or management controls to make it fit.
      final minimum = compact && actionWidth != null
          ? Space.target + 2 * (Space.sm + gap) + 6 * font + actionWidth!
          : 360.0;
      final stacked = action != null && (box.maxWidth < minimum || font > 18);
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.xs),
        child: ListTile(
          shape: const RoundedRectangleBorder(borderRadius: Space.control),
          tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm),
          horizontalTitleGap: gap,
          minTileHeight: compact ? Space.target + Space.sm : null,
          minVerticalPadding: compact ? Space.xs : Space.sm,
          leading: leading,
          title: title,
          subtitle: Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: stacked
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      subtitle,
                      const SizedBox(height: Space.xs),
                      action!,
                    ],
                  )
                : subtitle,
          ),
          trailing: stacked ? null : action,
          onTap: onTap,
          onLongPress: onLongPress,
        ),
      );
    },
  );
}

/// The same local package facts are shown before and after installation.
List<Widget> sourcePackageLabels(
  BuildContext context,
  String language,
  int version,
) {
  final s = context.l10n;
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final style = theme.textTheme.labelSmall;
  return [
    Text(
      language.toUpperCase(),
      semanticsLabel: s.sourceInstallLanguage(language),
      style: style?.copyWith(
        color: colors.primary,
        fontWeight: FontWeight.w700,
      ),
    ),
    Text(
      s.sourceInstallVersion(version),
      style: style?.copyWith(color: colors.onSurfaceVariant),
    ),
    DecoratedBox(
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: Space.pill,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 1),
        child: Text(
          s.sourceInstallWasm,
          style: style?.copyWith(color: colors.onSecondaryContainer),
        ),
      ),
    ),
  ];
}
