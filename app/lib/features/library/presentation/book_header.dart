import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Shared title, artwork and status interactions for saved and online books.
class BookHeader extends StatelessWidget {
  const BookHeader({
    super.key,
    required this.title,
    required this.author,
    this.source,
    this.onSearch,
    this.publicationStatus,
    this.savedPublicationStatus,
    this.tracked = false,
    this.onTrack,
    this.inLibrary = false,
    this.onOrganize,
    this.offlineStatus,
    this.updatedLabel,
    this.showBackdrop = false,
    required this.chapters,
    this.chapterLabel,
    required this.read,
    required this.cover,
  });
  final String title;
  final String author;
  final String? source;
  final VoidCallback? onSearch;
  final int? publicationStatus;
  final int? savedPublicationStatus;
  final bool tracked;
  final bool inLibrary;
  final VoidCallback? onTrack;
  final VoidCallback? onOrganize;
  final String? offlineStatus;
  final String? updatedLabel;
  final bool showBackdrop;
  final int chapters;
  final String? chapterLabel;
  final int read;
  final Widget Function(double width) cover;

  Future<void> _showTitle(BuildContext context) async {
    final search = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectableText(title),
            if (author.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              SelectableText(author, style: Theme.of(context).textTheme.bodyMedium),
            ],
            if (source case final name? when name.isNotEmpty) ...[
              const SizedBox(height: Space.xs),
              SelectableText(name, style: Theme.of(context).textTheme.labelLarge),
            ],
            const SizedBox(height: Space.md),
            TextButton(
              onPressed: () => copyText(context, title),
              child: Text(context.l10n.bookCopyTitle),
            ),
            if (onSearch != null)
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.l10n.sourceHubSearchAll),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.close),
          ),
        ],
      ),
    );
    if (context.mounted && search == true) onSearch?.call();
  }

  void _preview(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) {
      final size = MediaQuery.sizeOf(context);
      final width = (size.height * .50).clamp(0.0, size.width * .78);
      return Dialog(
        backgroundColor: Colors.transparent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              excludeFromSemantics: true,
              onTap: () => Navigator.pop(context),
              child: InteractiveViewer(child: Center(child: cover(width))),
            ),
            Align(
              alignment: AlignmentDirectional.topEnd,
              child: IconButton.filledTonal(
                tooltip: context.l10n.close,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _artwork(BuildContext context, double width) => Semantics(
    label: context.l10n.bookCover,
    button: true,
    child: InkWell(
      onTap: () => _preview(context),
      borderRadius: Space.control,
      child: ClipRRect(
        borderRadius: Space.control,
        child: SizedBox(
          width: width,
          height: width * Space.compactCoverRatio,
          child: FittedBox(fit: BoxFit.cover, child: cover(width)),
        ),
      ),
    ),
  );

  Widget _title(BuildContext context, TextStyle? style) => Semantics(
    header: true,
    button: true,
    child: InkWell(
      onLongPress: () => copyText(context, title),
      onTap: () => _showTitle(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Space.target),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            title,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ),
    ),
  );

  Widget _savedBook(
    BuildContext context,
    String status,
    IconData statusIcon,
    double progress,
  ) {
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final colors = theme.colorScheme;
    final strings = context.l10n;
    final readLabel = strings.bookReadCount(read, chapters);
    final secondary = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            if (showBackdrop)
              Positioned.fill(
                child: ExcludeSemantics(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: ClipRRect(
                        borderRadius: Space.card,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Blur the small thumbnail before scaling it up.
                            FittedBox(
                              fit: BoxFit.cover,
                              child: ImageFiltered(
                                imageFilter: ImageFilter.blur(sigmaX: 9, sigmaY: 9),
                                child: cover(112),
                              ),
                            ),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: AlignmentDirectional.topStart,
                                  end: AlignmentDirectional.bottomEnd,
                                  colors: [
                                    colors.surface.withValues(alpha: .70),
                                    colors.surface.withValues(alpha: .94),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: showBackdrop
                  ? const EdgeInsets.all(Space.lg)
                  : const EdgeInsets.symmetric(vertical: Space.sm),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final scale = MediaQuery.textScalerOf(context).scale(16);
                  final stack = width < 236 || width < scale * 16;
                  final coverWidth = (width * (stack ? .42 : .32))
                      .clamp(80.0, 144.0)
                      .clamp(0.0, width);
                  final art = Material(
                    color: colors.surfaceContainerHigh,
                    borderRadius: Space.control,
                    elevation: MediaQuery.highContrastOf(context) ? 0 : 2,
                    child: _artwork(context, coverWidth),
                  );
                  final metadata = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (source?.isNotEmpty == true)
                        Text(
                          source!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: type.labelLarge?.copyWith(color: colors.primary),
                        ),
                      _title(
                        context,
                        (width < 340 ? type.titleLarge : type.headlineSmall)
                            ?.copyWith(fontWeight: FontWeight.w700, height: 1.18),
                      ),
                      if (author.isNotEmpty)
                        Text(
                          author,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: type.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      const SizedBox(height: Space.md),
                      Row(
                        children: [
                          Icon(statusIcon, size: 16, color: colors.primary),
                          const SizedBox(width: Space.xs),
                          Expanded(child: Text(status, style: type.labelLarge)),
                        ],
                      ),
                      if (updatedLabel case final updated?) ...[
                        const SizedBox(height: Space.xs),
                        Text(updated, style: secondary),
                      ],
                    ],
                  );
                  if (stack) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: art),
                        const SizedBox(height: Space.md),
                        metadata,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      art,
                      const SizedBox(width: Space.lg),
                      Expanded(child: metadata),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: Space.xs),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            Tooltip(
              message: strings.categoryRuleOrganize,
              child: TextButton.icon(
                onPressed: onOrganize,
                icon: const Icon(Icons.library_add_check_outlined, size: 19),
                label: Text(strings.inLibrary),
              ),
            ),
            if (onTrack != null || tracked)
              Tooltip(
                message: strings.tracking,
                child: TextButton.icon(
                  onPressed: onTrack,
                  icon: Icon(
                    tracked ? Icons.sync_rounded : Icons.sync_disabled_rounded,
                    size: 19,
                  ),
                  label: Text(tracked ? strings.tracked : strings.notTracked),
                ),
              ),
          ],
        ),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ExcludeSemantics(child: Text(readLabel, style: type.labelLarge)),
            if (offlineStatus case final offline?)
              Text(offline, style: secondary),
          ],
        ),
        const SizedBox(height: Space.sm),
        LinearProgressIndicator(
          semanticsValue: readLabel,
          value: progress,
          minHeight: 6,
          borderRadius: Space.pill,
          color: colors.primary,
          backgroundColor: colors.surfaceContainerHighest,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final colors = theme.colorScheme;
    final large = MediaQuery.textScalerOf(context).scale(16) >= 20.8;
    final width = large ? 88.0 : 104.0;
    final titleStyle = (large ? type.titleMedium : type.titleLarge)?.copyWith(
      fontWeight: FontWeight.bold,
    );
    final status = switch (publicationStatus) {
      null || 0 => savedPublicationStatus,
      final code => code,
    };
    final strings = context.l10n;
    final publication = strings.bookPublication(status);
    final local = publication == null && source == null;
    final statusLabel =
        publication ?? (local ? strings.bookLocal : strings.unknown);
    final statusIcon = switch (status) {
      1 => Icons.schedule_rounded,
      2 || 4 => Icons.done_all_rounded,
      _ => local ? Icons.menu_book_rounded : Icons.info_rounded,
    };
    final progress = chapters == 0 ? 0.0 : (read / chapters).clamp(0.0, 1.0);
    if (inLibrary) return _savedBook(context, statusLabel, statusIcon, progress);
    Widget stat(
      String value,
      String label, {
      int flex = 10,
      IconData? icon,
      VoidCallback? onTap,
    }) => Expanded(
      flex: flex,
      child: InkWell(
        borderRadius: Space.control,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 22,
                  color: colors.primary,
                ),
                const SizedBox(height: Space.xs),
              ],
              Text(value, textAlign: TextAlign.center, style: type.titleSmall),
              const SizedBox(height: 2),
              Text(
                label,
                textAlign: TextAlign.center,
                style: type.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(26),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _artwork(context, width),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (source?.isNotEmpty == true) ...[
                          Text(
                            source!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type.labelMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        _title(context, titleStyle),
                        if (author.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            author,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.primaryContainer.withValues(
                              alpha: .68,
                            ),
                            borderRadius: large ? Space.control : Space.pill,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            child: Wrap(
                              spacing: 5,
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Icon(
                                  statusIcon,
                                  color: colors.onPrimaryContainer,
                                  size: 14,
                                ),
                                Text(
                                  statusLabel,
                                  textAlign: large ? TextAlign.center : null,
                                  style: type.labelMedium?.copyWith(
                                    color: colors.onPrimaryContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.md),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    stat(
                      context.l10n.formatNumber(chapters),
                      chapterLabel ?? context.l10n.chapters,
                      icon: Icons.menu_book_rounded,
                    ),
                    stat(
                      strings.formatNumber(read),
                      strings.read,
                      icon: Icons.done_all_rounded,
                    ),
                    stat(
                      tracked ? context.l10n.tracked : context.l10n.notTracked,
                      context.l10n.tracking,
                      icon: Icons.sync_rounded,
                      flex: 14,
                      onTap: onTrack,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Space.sm),
              LinearProgressIndicator(
                semanticsValue: strings.bookReadCount(read, chapters),
                value: progress,
                minHeight: 5,
                borderRadius: Space.pill,
                backgroundColor: colors.primary.withValues(alpha: .12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BookSynopsis extends StatefulWidget {
  const BookSynopsis({super.key, required this.text});
  final String text;
  @override
  State<BookSynopsis> createState() => _BookSynopsisState();
}

class _BookSynopsisState extends State<BookSynopsis> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.text.trim().isEmpty) return const SizedBox.shrink();
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 120),
      alignment: Alignment.topCenter,
      child: InkWell(
        onTap: () => setState(() => expanded = !expanded),
        onLongPress: () => copyText(context, widget.text),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.bookSynopsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      color: theme.colorScheme.primary,
                      semanticLabel: expanded
                          ? context.l10n.bookCollapse
                          : context.l10n.bookExpand,
                    ),
                  ],
                ),
              ),
              Text(
                widget.text.trim(),
                maxLines: expanded ? null : 4,
                overflow: expanded ? null : TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  height: 22 / 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// IReader-style compact tonal tag/category chips with `+N` expansion.
class BookTagChips extends StatefulWidget {
  const BookTagChips({
    super.key,
    required this.title,
    required this.tags,
    this.maxCollapsed = 3,
    this.onManage,
    this.emptyLabel,
  });

  final String title;
  final List<String> tags;
  final int maxCollapsed;
  final VoidCallback? onManage;
  final String? emptyLabel;

  @override
  State<BookTagChips> createState() => _BookTagChipsState();
}

class _BookTagChipsState extends State<BookTagChips> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (widget.tags.isEmpty && widget.onManage == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final canExpand = widget.tags.length > widget.maxCollapsed;
    final hasOverflow = !_expanded && canExpand;
    final shown = hasOverflow
        ? widget.tags.take(widget.maxCollapsed).toList()
        : widget.tags;
    final hiddenCount = widget.tags.length - shown.length;

    Widget chip(String label, {IconData? icon, VoidCallback? onTap, String? hint}) =>
        ActionChip(
          tooltip: hint ?? label,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
          avatar: icon == null ? null : Icon(icon, size: 16),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          onPressed: onTap,
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.tags.isNotEmpty && widget.onManage != null)
                IconButton(
                  tooltip: context.l10n.bookManageCategories,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: widget.onManage,
                ),
            ],
          ),
          const SizedBox(height: Space.xs),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              if (widget.tags.isEmpty)
                chip(
                  widget.emptyLabel ?? context.l10n.bookAddCategory,
                  icon: Icons.add_rounded,
                  onTap: widget.onManage,
                )
              else ...[
                for (final tag in shown) chip(tag, onTap: widget.onManage),
                if (canExpand)
                  chip(
                    hasOverflow
                        ? '+${context.l10n.formatNumber(hiddenCount)}'
                        : context.l10n.bookCollapse,
                    hint: hasOverflow ? context.l10n.bookExpand : null,
                    icon: hasOverflow ? Icons.expand_more : Icons.expand_less,
                    onTap: () => setState(() => _expanded = !_expanded),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
