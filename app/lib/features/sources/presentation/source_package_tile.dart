import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

/// Source rows can sit in a narrower pane than the window. Keep the package
/// identity readable and move the entire action group below it when needed.
class SourcePackageTile extends StatelessWidget {
  const SourcePackageTile({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.action,
    required this.onTap,
    this.onLongPress,
  });

  final Widget leading, title, subtitle;
  final Widget? action;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final stacked =
          action != null &&
          (box.maxWidth < 360 ||
              MediaQuery.textScalerOf(context).scale(14) > 18);
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.xs),
        child: ListTile(
          shape: const RoundedRectangleBorder(borderRadius: Space.control),
          tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm),
          horizontalTitleGap: Space.md,
          minVerticalPadding: Space.sm,
          leading: leading,
          title: title,
          subtitle: Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: stacked
                ? Column(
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
