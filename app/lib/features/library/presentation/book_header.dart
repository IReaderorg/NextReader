import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';

/// Shared title, artwork and status interactions for saved and online books.
class BookHeader extends StatelessWidget {
  const BookHeader({
    super.key,
    required this.title,
    required this.author,
    this.source,
    this.onSearch,
    this.onAuthorSearch,
    this.publicationStatus,
    this.savedPublicationStatus,
    this.tracked = false,
    this.onTrack,
    this.inLibrary = false,
    this.loading = false,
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
  final ValueChanged<String>? onAuthorSearch;
  final int? publicationStatus;
  final int? savedPublicationStatus;
  final bool tracked;
  final bool inLibrary;
  final bool loading;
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
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final access = security?.artRevision;
    bool current() =>
        context.mounted &&
        route.isActive &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.coverSession == session &&
        security?.artRevision == access &&
        security?.sealed != true &&
        security?.busy != true;
    if (!current()) return;
    void close(BuildContext dialog, [bool? result]) {
      if (ModalRoute.of(dialog)?.isCurrent == true) {
        Navigator.pop(dialog, result);
      }
    }

    final search = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectableText(title, textDirection: context.labelDirection(title)),
            if (author.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              SelectableText(
                author,
                textDirection: context.labelDirection(author),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            if (source case final name? when name.isNotEmpty) ...[
              const SizedBox(height: Space.xs),
              SelectableText(
                name,
                textDirection: context.labelDirection(name),
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ],
            const SizedBox(height: Space.md),
            TextButton(
              onPressed: () {
                if (current() && ModalRoute.of(context)?.isCurrent == true) {
                  copyText(context, title);
                }
              },
              child: Text(context.l10n.bookCopyTitle),
            ),
            if (onSearch != null)
              TextButton(
                onPressed: () => close(context, true),
                child: Text(context.l10n.sourceHubSearchAll),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => close(context),
            child: Text(context.l10n.close),
          ),
        ],
      ),
    );
    if (search == true && current() && route.isCurrent) onSearch?.call();
  }

  void _preview(BuildContext context) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    showDialog<void>(
      context: context,
      builder: (dialog) {
        final size = MediaQuery.sizeOf(dialog);
        final width = (size.height * .50).clamp(0.0, size.width * .78);
        void close() {
          if (ModalRoute.of(dialog)?.isCurrent == true) Navigator.pop(dialog);
        }

        return Dialog(
          backgroundColor: Colors.transparent,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                excludeFromSemantics: true,
                onTap: close,
                child: InteractiveViewer(
                  child: Center(child: context.mounted ? cover(width) : null),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.topEnd,
                child: IconButton.filledTonal(
                  tooltip: dialog.l10n.close,
                  onPressed: close,
                  icon: const Icon(Icons.close),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _artwork(BuildContext context, double width) => Semantics(
    label: context.l10n.bookCover,
    button: !loading,
    excludeSemantics: loading,
    child: InkWell(
      onTap: loading ? null : () => _preview(context),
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
    button: !loading,
    onTapHint: loading ? null : context.l10n.bookShowTitle,
    onLongPressHint: loading ? null : context.l10n.bookCopyTitle,
    child: InkWell(
      onLongPress: loading ? null : () => copyText(context, title),
      onTap: loading ? null : () => _showTitle(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Space.target),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: MetadataLabel(title, maxLines: 4, style: style),
        ),
      ),
    ),
  );

  Widget _byline(BuildContext context) {
    final theme = Theme.of(context);
    final search = onAuthorSearch;
    final label = MetadataLabel(
      author,
      maxLines: 2,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: search == null
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.primary,
      ),
    );
    if (search == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Space.target),
        child: Align(alignment: AlignmentDirectional.centerStart, child: label),
      );
    }
    return Semantics(
      button: true,
      label: context.l10n.author,
      child: Tooltip(
        message: context.l10n.bookFlowAuthorSearch,
        triggerMode: TooltipTriggerMode.manual,
        child: InkWell(
          borderRadius: Space.control,
          onTap: () => search(author),
          onLongPress: () => copyText(context, author),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Space.target),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                const SizedBox(width: Space.xs),
                Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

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
    final hasAuthor = author.trim().isNotEmpty;
    final readLabel = loading && chapterLabel != null
        ? chapterLabel!
        : strings.bookReadCount(read, chapters);
    final showStatus =
        !loading || strings.bookPublication(savedPublicationStatus) != null;
    final secondary = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            if (showBackdrop && !loading)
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
                                imageFilter: ImageFilter.blur(
                                  sigmaX: 9,
                                  sigmaY: 9,
                                ),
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
                  final compact = width < 248 || width < scale * 16;
                  final wide = width >= 560 && width >= scale * 28;
                  final separateStatus =
                      compact && (hasAuthor || source?.isNotEmpty == true);
                  final gap = compact ? Space.md : Space.lg;
                  final coverWidth = (width * .31)
                      .clamp(72.0, wide ? 160.0 : 128.0)
                      .clamp(0.0, width);
                  final art = Material(
                    color: colors.surfaceContainerHigh,
                    borderRadius: Space.control,
                    elevation: MediaQuery.highContrastOf(context) ? 0 : 2,
                    child: _artwork(context, coverWidth),
                  );
                  final heading = _title(
                    context,
                    (width < 340 || compact
                            ? type.titleLarge
                            : type.headlineSmall)
                        ?.copyWith(fontWeight: FontWeight.w700, height: 1.18),
                  );
                  final publication = Wrap(
                    spacing: Space.lg,
                    runSpacing: Space.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(statusIcon, size: 16, color: colors.primary),
                          const SizedBox(width: Space.xs),
                          Flexible(child: Text(status, style: type.labelLarge)),
                        ],
                      ),
                      if (updatedLabel case final updated?)
                        Text(updated, style: secondary),
                    ],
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
                          style: type.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                      if (!compact) heading,
                      if (compact && hasAuthor && source?.isNotEmpty == true)
                        const SizedBox(height: Space.xs),
                      if (hasAuthor) _byline(context),
                      if (showStatus && !separateStatus) ...[
                        if (!compact && !hasAuthor)
                          const SizedBox(height: Space.md),
                        publication,
                      ],
                    ],
                  );
                  // Give the title the full line when large type would leave
                  // a narrow column. Keep the cover beside the shorter labels.
                  final stack = width - coverWidth - gap < scale * 4;
                  final identity = stack
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(child: art),
                            const SizedBox(height: Space.sm),
                            metadata,
                          ],
                        )
                      : Row(
                          children: [
                            art,
                            SizedBox(width: gap),
                            Expanded(child: metadata),
                          ],
                        );
                  if (!compact) return identity;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      heading,
                      const SizedBox(height: Space.sm),
                      identity,
                      if (showStatus && separateStatus) ...[
                        const SizedBox(height: Space.sm),
                        publication,
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: Space.xs),
        if (!loading)
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: Space.sm,
            overflowSpacing: Space.xs,
            overflowAlignment: OverflowBarAlignment.start,
            children: [
              Tooltip(
                message: strings.categoryRuleOrganize,
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, Space.target),
                  ),
                  onPressed: onOrganize,
                  icon: const Icon(Icons.library_add_check_outlined, size: 19),
                  label: Text(strings.inLibrary),
                ),
              ),
              if (onTrack != null || tracked)
                Tooltip(
                  message: strings.tracking,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, Space.target),
                    ),
                    onPressed: onTrack,
                    icon: Icon(
                      tracked
                          ? Icons.sync_rounded
                          : Icons.sync_disabled_rounded,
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
            ExcludeSemantics(
              excluding: !loading,
              child: Text(readLabel, style: type.labelLarge),
            ),
            if (offlineStatus case final offline?)
              Text(offline, style: secondary),
          ],
        ),
        const SizedBox(height: Space.sm),
        if (!loading)
          LinearProgressIndicator(
            semanticsLabel: readLabel,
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
    if (inLibrary) {
      return _savedBook(context, statusLabel, statusIcon, progress);
    }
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
                Icon(icon, size: 22, color: colors.primary),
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
                semanticsLabel: strings.bookReadCount(read, chapters),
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
  const BookSynopsis({super.key, required this.text, this.preview = false});
  final String text;
  final bool preview;
  @override
  State<BookSynopsis> createState() => _BookSynopsisState();
}

class _BookSynopsisState extends State<BookSynopsis> {
  static const _lines = 4;
  late String _text = widget.text.trim();
  bool _expanded = false;
  bool _overflow = false;
  Object? _measurement;

  @override
  void didUpdateWidget(BookSynopsis oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    _text = widget.text.trim();
    _expanded = false;
    _measurement = null;
  }

  bool _canExpand(BuildContext context, TextStyle style, double width) {
    final direction = Directionality.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final key = (width, style, direction, scale, locale);
    if (key == _measurement) return _overflow;

    // Probe a short prefix first. Only inspect the rest if the prefix
    // actually fits, for example on a very wide display.
    bool exceeds(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: direction,
        textScaler: scale,
        locale: locale,
        maxLines: _lines,
        ellipsis: '…',
      );
      try {
        painter.layout(maxWidth: width);
        return painter.didExceedMaxLines;
      } finally {
        painter.dispose();
      }
    }

    _overflow =
        (_text.length > 1024 && exceeds(_text.substring(0, 1024))) ||
        exceeds(_text);
    _measurement = key;
    return _overflow;
  }

  void _copy() => copyText(context, widget.text);

  @override
  Widget build(BuildContext context) {
    if (_text.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final s = context.l10n;
    final reduce =
        MediaQuery.disableAnimationsOf(context) ||
        ReadingScope.maybeOf(context)?.reduceMotion == true;
    final style = DefaultTextStyle.of(context).style
        .merge(theme.textTheme.bodyMedium)
        .copyWith(
          height: 22 / 14,
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: 6),
      child: widget.preview
          ? Text(
              _text,
              maxLines: _lines,
              overflow: TextOverflow.ellipsis,
              style: style,
            )
          : LayoutBuilder(
              builder: (context, box) {
                final canExpand = _canExpand(context, style, box.maxWidth);
                final collapsed = canExpand && !_expanded;
                final label = collapsed ? s.bookExpand : s.bookCollapse;
                void toggle() => setState(() => _expanded = !_expanded);
                final content = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              s.bookSynopsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: s.copy,
                          onPressed: _copy,
                          icon: const Icon(Icons.copy_outlined),
                        ),
                        if (canExpand)
                          Semantics(
                            expanded: _expanded,
                            child: IconButton(
                              tooltip: label,
                              onPressed: toggle,
                              icon: Icon(
                                collapsed
                                    ? Icons.expand_more
                                    : Icons.expand_less,
                              ),
                            ),
                          ),
                      ],
                    ),
                    Text(
                      _text,
                      maxLines: collapsed ? _lines : null,
                      overflow: collapsed
                          ? TextOverflow.ellipsis
                          : TextOverflow.visible,
                      style: style,
                    ),
                  ],
                );
                return InkWell(
                  canRequestFocus: false,
                  excludeFromSemantics: true,
                  onTap: canExpand ? toggle : null,
                  onLongPress: _copy,
                  child: reduce
                      ? content
                      : AnimatedSize(
                          duration: const Duration(milliseconds: 120),
                          alignment: Alignment.topCenter,
                          child: content,
                        ),
                );
              },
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
    this.isCategoryList = false,
    this.onManage,
    this.emptyLabel,
  });

  final String title;
  final List<String> tags;
  final int maxCollapsed;
  final bool isCategoryList;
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
    final s = context.l10n;

    Widget chip(
      String label, {
      IconData? icon,
      VoidCallback? onTap,
      String? countAction,
    }) {
      final result = ActionChip(
        tooltip: countAction == null ? label : null,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        avatar: icon == null ? null : Icon(icon, size: 16),
        label: countAction == null
            ? MetadataLabel(label)
            : Semantics(
                label: countAction,
                excludeSemantics: true,
                child: Text(label, textDirection: TextDirection.ltr),
              ),
        onPressed: onTap,
      );
      if (countAction == null) return result;
      return Tooltip(
        message: countAction,
        excludeFromSemantics: true,
        child: result,
      );
    }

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
                        ? s.bookMoreCount(hiddenCount)
                        : s.bookShowFewer,
                    countAction: !hasOverflow
                        ? null
                        : widget.isCategoryList
                        ? s.bookMoreCategories(hiddenCount)
                        : s.bookMoreGenres(hiddenCount),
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
