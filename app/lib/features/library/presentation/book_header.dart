import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import 'book_cover.dart' show BookCoverBackdrop;

/// Full-bleed atmospheric cover backdrop painted behind a transparent
/// [DetailAppBar] and status bar. Uses a [ShaderMask] alpha dissolve so the
/// bottom edge reaches full transparency before the container boundary with
/// zero visible seam on any theme or scroll offset.
class DetailBackdropLayer extends StatelessWidget {
  const DetailBackdropLayer({
    super.key,
    required this.scrollOffset,
    required this.height,
    required this.cover,
  });

  final ValueListenable<double> scrollOffset;
  final double height;
  final Widget cover;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final isDark = theme.brightness == Brightness.dark;
    final backdrop = SizedBox(
      height: height,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.0, 0.42, 0.74, 0.92, 1.0],
          colors: [
            Color(0xFFFFFFFF),
            Color(0xCCFFFFFF),
            Color(0x40FFFFFF),
            Color(0x00FFFFFF),
            Color(0x00FFFFFF),
          ],
        ).createShader(rect),
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              FittedBox(
                fit: BoxFit.cover,
                alignment: const Alignment(0, -.25),
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: BookCoverBackdrop(child: cover),
                ),
              ),
              // Uniform veil so status bar icons and hero typography read
              // cleanly from the top edge with zero banded step under the bar.
              ColoredBox(
                color: surface.withValues(alpha: isDark ? 0.44 : 0.38),
              ),
              // Soft tonal accent wash so dark, monochrome, or muted covers
              // still carry atmospheric warmth and depth against the surface.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.35, -0.45),
                    radius: 1.25,
                    colors: [
                      colors.primary.withValues(alpha: isDark ? 0.22 : 0.14),
                      colors.tertiary.withValues(alpha: isDark ? 0.10 : 0.06),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.52, 1.0],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: ValueListenableBuilder<double>(
            valueListenable: scrollOffset,
            // Cache the blurred + masked backdrop texture once on the GPU so
            // scrolling only composites translate/opacity without re-blurring.
            child: RepaintBoundary(child: backdrop),
            builder: (context, rawOffset, child) {
              final offset = rawOffset.clamp(0.0, height);
              final opacity = (1.0 - (offset / 180.0)).clamp(0.0, 1.0);
              if (opacity <= 0.01) return const SizedBox.shrink();
              final shifted = offset <= 0.5
                  ? child!
                  : Transform.translate(
                      offset: Offset(0, -(offset * 0.35).roundToDouble()),
                      child: child,
                    );
              return opacity >= 0.99
                  ? shifted
                  : Opacity(opacity: opacity, child: shifted);
            },
          ),
        ),
      ),
    );
  }
}

/// Transparent scroll-reactive top bar for book & catalog detail screens.
/// Lets the atmospheric cover backdrop bleed behind the status bar and controls
/// at rest, then smoothly transitions into a solid surface bar as you scroll.
class DetailAppBar extends StatelessWidget implements PreferredSizeWidget {
  const DetailAppBar({
    super.key,
    required this.scrollOffset,
    required this.leadingWidth,
    required this.leading,
    required this.title,
    required this.actions,
    this.transparent = true,
    this.showTitleWhenTransparent = false,
    this.trailingInset = 0,
  });

  final ValueListenable<double> scrollOffset;
  final double leadingWidth;
  final Widget leading;
  final Widget title;
  final List<Widget> actions;
  final bool transparent;
  final bool showTitleWhenTransparent;
  final double trailingInset;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  Widget _scrimPill(
    BuildContext context,
    double t,
    Widget child, {
    bool circular = false,
  }) {
    final pillAlpha = (1.0 - t).clamp(0.0, 1.0);
    if (!transparent || pillAlpha <= 0.01) return child;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final isDark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surface.withValues(alpha: pillAlpha * (isDark ? 0.50 : 0.78)),
        borderRadius: circular ? null : BorderRadius.circular(999),
        shape: circular ? BoxShape.circle : BoxShape.rectangle,
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: pillAlpha * 0.30),
          width: 0.75,
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final isDark = theme.brightness == Brightness.dark;
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
    );
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: scrollOffset,
        builder: (context, rawOffset, _) {
          final offset = rawOffset.clamp(0.0, 260.0);
          final t = transparent
              ? Curves.easeOut.transform((offset / 32.0).clamp(0.0, 1.0))
              : 1.0;
          final bg = transparent
              ? Color.lerp(Colors.transparent, surface, t)!
              : Colors.transparent;
          final borderAlpha = transparent
              ? (((t - 0.80) / 0.20).clamp(0.0, 1.0) * 0.35)
              : 0.0;
          // Fade the AppBar title in only after the hero title scrolls out of view.
          final titleAlpha = !transparent || showTitleWhenTransparent
              ? 1.0
              : ((offset - 135.0) / 45.0).clamp(0.0, 1.0);
          return AppBar(
            toolbarHeight: kToolbarHeight,
            systemOverlayStyle: overlayStyle,
            backgroundColor: bg,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            leadingWidth: leadingWidth,
            leading: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: _scrimPill(context, t, leading, circular: true),
              ),
            ),
            centerTitle: false,
            titleSpacing: Space.sm,
            title: titleAlpha <= 0.01
                ? const SizedBox.shrink()
                : titleAlpha >= 0.99
                ? title
                : Opacity(opacity: titleAlpha, child: title),
            bottom: borderAlpha > 0.01
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(1),
                    child: Container(
                      height: 1,
                      color: colors.outlineVariant.withValues(
                        alpha: borderAlpha,
                      ),
                    ),
                  )
                : null,
            actions: [
              if (actions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _scrimPill(
                    context,
                    t,
                    Row(mainAxisSize: MainAxisSize.min, children: actions),
                  ),
                ),
              SizedBox(width: trailingInset + Space.xs),
            ],
          );
        },
      ),
    );
  }
}

class RemoveFromLibraryButton extends StatelessWidget {
  const RemoveFromLibraryButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    style: TextButton.styleFrom(minimumSize: const Size(0, Space.target)),
    onPressed: onPressed,
    icon: const Icon(Icons.remove_circle_outline_rounded, size: 19),
    label: Text(context.l10n.bookRemove),
  );
}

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
    this.libraryAction,
    this.sourceAction,
    this.onRemove,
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
  final Widget? libraryAction;
  final Widget? sourceAction;
  final VoidCallback? onRemove;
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final colors = theme.colorScheme;
    final settings = ReadingScope.maybeOf(context);
    final backdrop =
        showBackdrop &&
        !loading &&
        settings?.hideNovelBackdrop != true &&
        settings?.reduceMotion != true &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.highContrastOf(context) &&
        SecurityScope.maybeOf(context)?.hideArtwork != true;
    final code = switch (publicationStatus) {
      null || 0 => savedPublicationStatus,
      final value => value,
    };
    final strings = context.l10n;
    final publication = strings.bookPublication(code);
    final local = publication == null && source == null;
    final status = publication ?? (local ? strings.bookLocal : strings.unknown);
    final statusIcon = switch (code) {
      1 => Icons.schedule_rounded,
      2 || 4 => Icons.done_all_rounded,
      _ => local ? Icons.menu_book_rounded : Icons.info_rounded,
    };
    final progress = chapters == 0 ? 0.0 : (read / chapters).clamp(0.0, 1.0);
    final hasAuthor = author.trim().isNotEmpty;
    final readLabel = loading && chapterLabel != null
        ? chapterLabel!
        : strings.bookReadCount(read, chapters);
    final showStatus =
        !loading || strings.bookPublication(savedPublicationStatus) != null;
    final secondary = type.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    final isDark = theme.brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final heroTopPadding = backdrop ? Space.target + Space.xs : 0.0;
    final backdropHeight = Space.target * 3.4;

    Widget heroBanner() => Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: backdropHeight,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: RepaintBoundary(
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Sample the actual cover jacket softly across the card hero
                  // canvas so its color palette grounds the cover and metadata.
                  FittedBox(
                    fit: BoxFit.cover,
                    alignment: const Alignment(0, -.32),
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
                      child: BookCoverBackdrop(child: cover(200)),
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.28, 0.62, 0.86, 1.0],
                        colors: [
                          colors.surface.withValues(
                            alpha: isDark ? 0.28 : 0.20,
                          ),
                          colors.surface.withValues(
                            alpha: isDark ? 0.12 : 0.10,
                          ),
                          colors.surface.withValues(
                            alpha: isDark ? 0.72 : 0.78,
                          ),
                          colors.surface.withValues(alpha: 0.96),
                          colors.surface,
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
    );

    final belowHero = <Widget>[
      const SizedBox(height: Space.xs),
      if (!loading)
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            if (libraryAction case final action?)
              action
            else if (inLibrary)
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
                    tracked ? Icons.sync_rounded : Icons.sync_disabled_rounded,
                    size: 19,
                  ),
                  label: Text(tracked ? strings.tracked : strings.notTracked),
                ),
              ),
            if (inLibrary) RemoveFromLibraryButton(onPressed: onRemove),
            ?sourceAction,
          ],
        ),
      if (inLibrary || loading) ...[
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
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            if (backdrop) heroBanner(),
            Padding(
              padding: EdgeInsets.fromLTRB(
                backdrop ? Space.md : 0,
                heroTopPadding,
                backdrop ? Space.md : 0,
                Space.sm,
              ),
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
                  final art = DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: highContrast
                          ? null
                          : Border.all(
                              color: Colors.white.withValues(
                                alpha: isDark ? 0.16 : 0.55,
                              ),
                              width: 1,
                            ),
                      boxShadow: highContrast
                          ? const []
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: isDark ? 0.48 : 0.22,
                                ),
                                blurRadius: 20,
                                offset: const Offset(0, 10),
                              ),
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: isDark ? 0.26 : 0.10,
                                ),
                                blurRadius: 6,
                                offset: const Offset(0, 3),
                              ),
                            ],
                    ),
                    child: Material(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      elevation: 0,
                      child: _artwork(context, coverWidth),
                    ),
                  );
                  final heading = _title(
                    context,
                    (width < 340 || compact
                            ? type.titleLarge
                            : type.headlineSmall)
                        ?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.25,
                          height: 1.16,
                        ),
                  );
                  final publication = Wrap(
                    spacing: Space.md,
                    runSpacing: Space.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest.withValues(
                            alpha: 0.72,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(statusIcon, size: 14, color: colors.primary),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                status,
                                style: type.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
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
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.primaryContainer.withValues(
                                alpha: isDark ? 0.78 : 0.88,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              source!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.labelMedium?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      if (!compact) heading,
                      if (compact && hasAuthor && source?.isNotEmpty == true)
                        const SizedBox(height: Space.xs),
                      if (hasAuthor) _byline(context),
                      if (showStatus && !separateStatus) ...[
                        if (!compact && !hasAuthor)
                          const SizedBox(height: Space.sm),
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
                          crossAxisAlignment: CrossAxisAlignment.center,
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
        ...belowHero,
      ],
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
