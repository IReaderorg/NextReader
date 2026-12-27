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
    const gap = 12.0;
    const listPadding = EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8);
    final captionWidth = list && badges != null
        ? MediaQuery.sizeOf(context).width -
              listPadding.horizontal -
              coverWidth -
              gap -
              Space.target
        : 0.0;
    // Keep room for the cover, title and shortcut as badge labels grow.
    // A scaled list can run out of caption space before the grid switches
    // to its large-text layout.
    final separateBadges =
        list &&
        badges != null &&
        (MediaQuery.textScalerOf(context).scale(14) > 20 ||
            MediaQuery.sizeOf(context).width < 360 ||
            captionWidth < MediaQuery.textScalerOf(context).scale(12) * 18);
    late final caption = BookCaption(
      title: title,
      author: author,
      overlay: layout == ShelfLayout.compact,
    );
    Widget listContent() {
      final listAction = selected
          ? Icon(Icons.check_circle_rounded, color: colors.primary)
          : trailing;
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
          const SizedBox(width: gap),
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

    return Semantics(
      button: true,
      enabled: onTap == null ? false : null,
      selected: selected,
      label: layout == ShelfLayout.cover ? title : null,
      child: InkWell(
        focusNode: focusNode,
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: Space.book,
        child: list
            ? ColoredBox(
                color: selected ? colors.primaryContainer : Colors.transparent,
                child: Padding(padding: listPadding, child: listContent()),
              )
            : Column(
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
                  if (layout == ShelfLayout.comfortable)
                    Padding(
                      padding: const EdgeInsets.only(top: 7, left: 2, right: 2),
                      child: caption,
                    ),
                ],
              ),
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
              color: color.withValues(alpha: .84),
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
                stops: [0, .45, 1],
                colors: [
                  Colors.transparent,
                  Color(0xad000000),
                  Color(0xf0000000),
                ],
              ),
            ),
      padding: EdgeInsets.fromLTRB(4, simple ? 6 : 26, 4, 8),
      child: content,
    );
  }
}
