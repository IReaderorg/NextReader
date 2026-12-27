import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import 'source_badge.dart';

class InstalledSourceTile extends StatelessWidget {
  const InstalledSourceTile({
    super.key,
    required this.name,
    this.artwork,
    this.role,
    this.types,
    this.health,
    required this.language,
    required this.version,
    required this.adult,
    required this.enabled,
    required this.discover,
    required this.isPinned,
    required this.togglePin,
    required this.setEnabled,
    required this.onTap,
    required this.onLongPress,
  });

  final String name, language;
  final String? role, types, health;
  final Widget? artwork;
  final int version;
  final bool adult, enabled, discover, isPinned;
  final VoidCallback togglePin, onTap, onLongPress;
  final ValueChanged<bool> setEnabled;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: artwork ?? SourceBadge(name),
      title: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              language.toUpperCase(),
              semanticsLabel: s.sourceInstallLanguage(language),
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              s.sourceInstallVersion(version),
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: .16),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                child: Text(
                  s.sourceInstallWasm,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (role case final label?)
              Text(label, style: theme.textTheme.labelSmall),
            if (types case final label?)
              Text(label, style: theme.textTheme.labelSmall),
            if (health case final label?)
              Text(label, style: theme.textTheme.labelSmall),
            if (!enabled)
              Text(
                s.disabled,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.error,
                ),
              ),
            if (adult)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  child: Text(
                    s.sourceHubAdult,
                    semanticsLabel: s.adultContentWarning,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (discover && enabled)
            IconButton(
              tooltip: isPinned ? s.sourceHubUnpin : s.sourceHubPin,
              icon: Icon(
                isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                color: isPinned ? colors.primary : colors.onSurfaceVariant,
              ),
              onPressed: togglePin,
            )
          else
            Semantics(
              label: enabled
                  ? s.sourceHubDisable(name)
                  : s.sourceHubEnable(name),
              child: Switch(value: enabled, onChanged: setEnabled),
            ),
          IconButton(
            tooltip: s.sourceManagerActions(name),
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: onLongPress,
          ),
        ],
      ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
