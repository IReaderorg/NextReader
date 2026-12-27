import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// One bounded, scrollable shelf header. A chapter can be opened directly
/// only when the shelf supplies its ordinal. Media still opens its review.
class LibraryResume extends StatelessWidget {
  const LibraryResume({
    super.key,
    required this.art,
    required this.ratio,
    required this.title,
    required this.label,
    required this.onOpen,
    this.details,
    this.progress,
    this.nextTitle,
    this.nextLabel,
    this.onNextChapter,
  });

  final Widget art;
  final double ratio;
  final String title, label;
  final String? details, nextTitle, nextLabel;
  final double? progress;
  final VoidCallback onOpen;
  final VoidCallback? onNextChapter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    final large =
        MediaQuery.textScalerOf(context).scale(14) > 20 ||
        MediaQuery.sizeOf(context).width < 360;
    final information = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
        ),
        const SizedBox(height: Space.xs),
        MetadataLabel(title, maxLines: 2, style: theme.textTheme.titleMedium),
        if (details != null && details!.isNotEmpty)
          MetadataLabel(
            details!,
            maxLines: 2,
            style: theme.textTheme.bodySmall,
          ),
        if (nextTitle != null && nextLabel != null)
          Text(nextLabel!, style: theme.textTheme.labelMedium),
        if (nextTitle != null)
          MetadataLabel(
            nextLabel == null ? s.libraryModesNext(nextTitle!) : nextTitle!,
            maxLines: 2,
            style: theme.textTheme.bodyMedium,
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.shelfMargin,
        vertical: Space.sm,
      ),
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: Space.card,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.all(Space.md),
                  child: Row(
                    children: [
                      SizedBox(
                        width: large ? 48 : 72,
                        height: (large ? 48.0 : 72.0) * ratio,
                        child: ClipRRect(borderRadius: Space.book, child: art),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(child: information),
                      if (!large) ...[
                        const SizedBox(width: Space.sm),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: colors.primary,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (onNextChapter != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: Space.sm),
                  child: TextButton.icon(
                    onPressed: onNextChapter,
                    icon: const Icon(Icons.skip_next_rounded),
                    label: Text(s.nextChapter),
                  ),
                ),
              ),
            if (progress != null)
              LinearProgressIndicator(
                value: progress!.clamp(0.0, 1.0),
                semanticsLabel: s.progress,
              ),
          ],
        ),
      ),
    );
  }
}
