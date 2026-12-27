import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';

/// Shared frame for remote and local books. Callers own the cover loader,
/// badges and actions, while all layouts use the same title treatment.
class BookTile extends StatelessWidget {
  const BookTile({
    super.key,
    required this.title,
    required this.author,
    required this.layout,
    required this.cover,
    required this.onTap,
    this.onLongPress,
    this.focusNode,
    this.badges,
    this.trailing,
    this.coverRatio,
    this.progress,
    this.selected = false,
  });
  final String title, author;
  final ShelfLayout layout;
  final Widget cover;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final FocusNode? focusNode;
  final Widget? badges, trailing;
  final double? coverRatio, progress;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final list = layout == ShelfLayout.list;
    final ratio =
        coverRatio ??
        (layout == ShelfLayout.compact
            ? Space.compactCoverRatio
            : Space.coverRatio);
    final bar = progress == null
        ? null
        : Align(
            alignment: Alignment.bottomCenter,
            child: LinearProgressIndicator(
              value: progress!.clamp(0.0, 1.0),
              semanticsLabel: context.l10n.progress,
              backgroundColor: colors.surfaceContainerHighest,
              color: colors.primary,
              minHeight: Space.xs,
            ),
          );
    final coverWidth = ratio < 1 ? Space.target / ratio : 54.0;
    const listPadding = EdgeInsetsDirectional.fromSTEB(
      Space.lg,
      Space.sm,
      Space.xs,
      Space.sm,
    );
    late final caption = BookCaption(
      title: title,
      author: author,
      overlay: layout == ShelfLayout.compact,
    );
    Widget listContent(BuildContext context, BoxConstraints box) {
      final listAction = selected
          ? Icon(Icons.check_circle_rounded, color: colors.primary)
          : trailing;
      // The shelf may only occupy one pane of a much wider window.
      final scaler = MediaQuery.textScalerOf(context);
      final captionWidth = box.maxWidth - coverWidth - Space.md -
          (listAction == null ? 0 : Space.target);
      final separateBadges = badges != null &&
          (scaler.scale(14) > 20 || captionWidth < scaler.scale(12) * 18);
      final row = Row(
        crossAxisAlignment: separateBadges
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: coverWidth,
            height: coverWidth * ratio,
            child: ClipRRect(
              borderRadius: Space.book,
              child: bar == null
                  ? cover
                  : Stack(fit: StackFit.expand, children: [cover, bar]),
            ),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: badges == null || separateBadges
                ? caption
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      caption,
                      const SizedBox(height: Space.xs),
                      badges!,
                    ],
                  ),
          ),
          ?listAction,
        ],
      );
      if (!separateBadges) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          row,
          const SizedBox(height: Space.xs),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Space.md),
            child: badges!,
          ),
        ],
      );
    }

    final comfortable = layout == ShelfLayout.comfortable;
    Widget gridContent() {
      final card = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1 / ratio,
            child: ClipRRect(
              borderRadius: Space.book,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  cover,
                  if (layout == ShelfLayout.compact)
                    Align(
                      alignment: AlignmentDirectional.bottomStart,
                      child: caption,
                    ),
                  if (badges != null)
                    PositionedDirectional(
                      start: 0,
                      top: 0,
                      end: trailing != null ? Space.target : 0,
                      bottom: layout == ShelfLayout.comfortable
                          ? 0
                          : 56,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: badges!,
                      ),
                    ),
                  if (trailing != null)
                    Align(
                      alignment: AlignmentDirectional.topEnd,
                      child: trailing!,
                    ),
                  ?bar,
                  if (selected)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: .18),
                        borderRadius: Space.book,
                        border: Border.all(
                          width: 3,
                          color: colors.primary,
                        ),
                      ),
                      child: Center(
                        child: CircleAvatar(
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                          radius: 18,
                          child: const Icon(Icons.check, size: 22),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (comfortable)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                Space.sm,
                Space.sm,
                Space.sm,
                0,
              ),
              child: caption,
            ),
        ],
      );
      if (!comfortable) return card;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: selected
              ? colors.secondaryContainer
              : colors.surfaceContainerLow.withValues(alpha: .75),
          borderRadius: Space.control,
        ),
        child: card,
      );
    }

    return Semantics(
      button: true,
      enabled: onTap == null ? false : null,
      selected: selected,
      label: layout == ShelfLayout.cover ? title : null,
      child: InkWell(
        focusNode: focusNode,
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: comfortable ? Space.control : Space.book,
        child: list
            ? ColoredBox(
                color: selected ? colors.primaryContainer : Colors.transparent,
                child: Padding(
                  padding: listPadding,
                  child: LayoutBuilder(builder: listContent),
                ),
              )
            : gridContent(),
      ),
    );
  }
}

class BookCaption extends StatelessWidget {
  const BookCaption({
    super.key,
    required this.title,
    required this.author,
    this.overlay = false,
  });
  final String title, author;
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = overlay ? Colors.white : theme.colorScheme.onSurface;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MetadataLabel(
          title,
          maxLines: overlay ? 1 : 2,
          style:
              (overlay
                      ? theme.textTheme.labelSmall
                      : theme.textTheme.labelLarge)
                  ?.copyWith(
                    fontWeight: overlay ? FontWeight.bold : FontWeight.w600,
                    color: color,
                  ),
        ),
        if (author.trim().isNotEmpty)
          MetadataLabel(
            author,
            style: theme.textTheme.bodySmall?.copyWith(
              color: overlay
                  ? Colors.white
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
    if (!overlay) return content;
    final simple = MediaQuery.disableAnimationsOf(context);
    return Container(
      width: double.infinity,
      decoration: simple
          ? const BoxDecoration(color: Colors.black)
          : const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, .38, 1],
                colors: [
                  Colors.transparent,
                  Color(0xbc000000),
                  Color(0xf0000000),
                ],
              ),
            ),
      padding: EdgeInsets.fromLTRB(
        Space.sm,
        simple ? 6 : 26,
        Space.sm,
        Space.sm,
      ),
      child: content,
    );
  }
}
