import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';

class InstalledSourceTile extends StatelessWidget {
  const InstalledSourceTile({
    super.key,
    required this.name,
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
  final int version;
  final bool adult, enabled, discover, isPinned;
  final VoidCallback togglePin, onTap, onLongPress;
  final ValueChanged<bool> setEnabled;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final monogram = name.trim().isEmpty
        ? null
        : name.trim().characters.first.toUpperCase();
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: colors.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: ExcludeSemantics(
          child: monogram == null
              ? Icon(Icons.public, color: colors.onPrimaryContainer)
              : Text(
                  monogram,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (enabled) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.check_circle_rounded,
              semanticLabel: s.sourceHubEnabled,
              size: 16,
              color: const Color(0xFF2E7D32),
            ),
          ],
        ],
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
      trailing: discover
          ? IconButton(
              tooltip: isPinned ? s.sourceHubUnpin : s.sourceHubPin,
              icon: Icon(
                isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                color: isPinned ? colors.primary : colors.onSurfaceVariant,
              ),
              onPressed: togglePin,
            )
          : Semantics(
              label: enabled
                  ? s.sourceHubDisable(name)
                  : s.sourceHubEnable(name),
              child: Switch(value: enabled, onChanged: setEnabled),
            ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
