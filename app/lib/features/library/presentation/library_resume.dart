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
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    final next = onNextChapter == null
        ? null
        : FilledButton.tonalIcon(
            onPressed: onNextChapter,
            icon: const Icon(Icons.skip_next_rounded),
            label: Text(s.nextChapter),
          );
    final information = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
        ),
        const SizedBox(height: Space.xs),
        MetadataLabel(
          title,
          maxLines: 2,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        if (details != null && details!.isNotEmpty)
          MetadataLabel(
            details!,
            maxLines: 2,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        if (nextTitle != null) ...[
          const SizedBox(height: Space.sm),
          if (nextLabel != null)
            Text(
              nextLabel!,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.primary,
              ),
            ),
          MetadataLabel(
            nextLabel == null ? s.libraryModesNext(nextTitle!) : nextTitle!,
            maxLines: 2,
            style: theme.textTheme.bodyMedium,
          ),
        ],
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
        child: LayoutBuilder(
          builder: (context, box) {
            final compact = box.maxWidth < 340 || scaled > 20;
            final inline =
                next != null && !compact && box.maxWidth >= Space.tablet;
            final width = ratio < 1
                ? (compact ? 88.0 : 128.0)
                : (compact ? 56.0 : 76.0);
            final open = Semantics(
              button: true,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.all(Space.md),
                  child: Row(
                    children: [
                      SizedBox(
                        width: width,
                        height: width * ratio,
                        child: ClipRRect(
                          borderRadius: Space.control,
                          child: art,
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(child: information),
                      if (!compact && !inline) ...[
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
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (inline)
                  Row(
                    children: [
                      Expanded(child: open),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * .4,
                        ),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(
                            end: Space.md,
                          ),
                          child: next,
                        ),
                      ),
                    ],
                  )
                else ...[
                  open,
                  if (next != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: Space.md,
                          bottom: Space.sm,
                        ),
                        child: next,
                      ),
                    ),
                ],
                if (progress != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      Space.lg,
                      0,
                      Space.lg,
                      Space.md,
                    ),
                    child: LinearProgressIndicator(
                      value: progress!.clamp(0.0, 1.0),
                      semanticsLabel: s.progress,
                      minHeight: 6,
                      borderRadius: Space.pill,
                      backgroundColor: colors.surfaceContainerHighest,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
