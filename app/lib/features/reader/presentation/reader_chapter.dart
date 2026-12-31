import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';

import '../domain/reader_options.dart';
import 'paged_chapter.dart';
import 'reader_navigation.dart';
import 'reader_time.dart';

/// One chapter surface for page, scroll and infinite modes. Only the current
/// chapter owns the progress key. A page change rebuilds just the counter.
class ReaderChapter extends StatelessWidget {
  const ReaderChapter({
    super.key,
    required this.title,
    required this.index,
    required this.count,
    required this.active,
    required this.settings,
    required this.onAction,
    required this.child,
    this.sliverBody,
    this.pages,
    this.onJumpToPage,
    this.elapsed,
    this.estimatedMinutes,
    this.headerInViewport = false,
    this.finding = false,
    this.pagedBarVisible = false,
  });

  final Duration Function()? elapsed;
  final int? estimatedMinutes;
  final String title;
  final int index, count;
  final bool active;
  // A hidden dock gives the viewport the active title and restore action.
  final bool headerInViewport;
  final bool finding;
  final bool pagedBarVisible;
  final ReadingPreferences settings;
  final ValueChanged<ReadingAction> onAction;
  final Widget child;
  final Widget? sliverBody;
  final ValueListenable<PageProgress?>? pages;
  final VoidCallback? onJumpToPage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paged = pages != null;
    final options = settings.readerOptions;
    final body =
        sliverBody != null ||
            options.contentTop == 0 && options.contentBottom == 0
        ? child
        : Padding(
            padding: EdgeInsets.only(
              top: options.contentTop.toDouble(),
              bottom: options.contentBottom.toDouble(),
            ),
            child: child,
          );
    final prose = settings.prose;
    final headingStyle =
        (paged ? theme.textTheme.titleMedium : theme.textTheme.headlineMedium)
            ?.copyWith(
              fontFamily: prose.fontFamily,
              fontFamilyFallback: prose.fontFamilyFallback,
            );
    final heading = Text(
      title,
      style: headingStyle,
      maxLines: paged ? 1 : null,
      overflow: paged ? TextOverflow.ellipsis : null,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!paged || !finding) ...[
          if (settings.showPageNumber ||
              settings.showCurrentTime ||
              elapsed != null) ...[
            DefaultTextStyle(
              style: theme.textTheme.labelLarge!.copyWith(
                color: theme.colorScheme.primary,
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: Space.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (settings.showPageNumber)
                    // Keep the inline jump target's footprint even when the
                    // dock owns the action or page numbers are recalculating.
                    ConstrainedBox(
                      constraints: paged && active && onJumpToPage != null
                          ? const BoxConstraints(
                              minWidth: Space.target,
                              minHeight: Space.target,
                            )
                          : const BoxConstraints(),
                      child: ReaderCounter(
                        index: index,
                        count: count,
                        active: active,
                        pages: pages,
                        onJumpToPage: onJumpToPage,
                        reserveSpace: pagedBarVisible,
                        stabilizeWidth:
                            paged &&
                            (settings.showCurrentTime || elapsed != null),
                      ),
                    ),
                  if (elapsed != null)
                    active
                        ? ReaderTime(
                            elapsed: elapsed,
                            estimatedMinutes: estimatedMinutes,
                          )
                        : const SizedBox.square(dimension: 24),
                  if (settings.showCurrentTime) const ReaderTime(),
                ],
              ),
            ),
            const SizedBox(height: Space.sm),
          ],
          Semantics(
            container: !headerInViewport,
            header: headerInViewport ? null : true,
            excludeSemantics: headerInViewport,
            // Only paged mode hides the title behind the dock while keeping
            // its height, so scrolling chapters need no opacity layer.
            child: paged
                ? Opacity(
                    opacity: pagedBarVisible ? 0 : 1,
                    alwaysIncludeSemantics: true,
                    child: heading,
                  )
                : heading,
          ),
          SizedBox(height: paged ? Space.sm : Space.section),
        ],
        if (paged) Expanded(child: body) else body,
      ],
    );
    if (sliverBody case final rows?) {
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: ReaderTouchSurface(
              options: settings.readerOptions,
              onAction: onAction,
              child: content,
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(
              top: options.contentTop.toDouble(),
              bottom: options.contentBottom.toDouble(),
            ),
            sliver: rows,
          ),
        ],
      );
    }
    return ReaderTouchSurface(
      options: settings.readerOptions,
      onAction: onAction,
      child: paged
          ? Padding(
              padding: EdgeInsets.only(
                left: settings.sideMargin,
                right:
                    settings.readerOptions.rightMargin?.toDouble() ??
                    settings.sideMargin,
                top: settings.verticalMargin,
                bottom:
                    settings.readerOptions.bottomMargin?.toDouble() ??
                    settings.verticalMargin,
              ),
              child: content,
            )
          : content,
    );
  }
}

/// Keep the inline counter's layout when the floating bar takes its place.
/// Removing that space would repaginate the chapter on every controls tap.
class ReaderCounter extends StatelessWidget {
  const ReaderCounter({
    super.key,
    required this.index,
    required this.count,
    required this.pages,
    this.onJumpToPage,
    this.active = true,
    this.reserveSpace = false,
    this.stabilizeWidth = false,
  });

  final int index, count;
  final bool active, reserveSpace, stabilizeWidth;
  final VoidCallback? onJumpToPage;
  final ValueListenable<PageProgress?>? pages;

  Widget _counter(BuildContext context, PageProgress? page) {
    final strings = context.l10n;
    final current = (page?.page ?? index) + 1;
    final total = page?.count ?? count;
    final action = onJumpToPage;
    final canJump =
        active && !reserveSpace && page != null && total > 1 && action != null;
    final counter = Text(
      strings.chapterRatio(current, total),
      key: active && !reserveSpace ? const Key('reader-position') : null,
      // The toolbar and the inline counter sit on different surfaces.
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: DefaultTextStyle.of(context).style.color),
      semanticsLabel: page == null
          ? strings.chapterPosition(current, total)
          : strings.setupPosition(current, total),
    );
    final value = Semantics(
      container: true,
      button: canJump ? true : null,
      child: canJump
          ? ReaderTouchSurface.action(
              child: Tooltip(
                message: strings.imageReaderJump,
                child: InkWell(
                  borderRadius: Space.control,
                  onTap: action,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    widthFactor: 1,
                    heightFactor: 1,
                    child: counter,
                  ),
                ),
              ),
            )
          : counter,
    );
    if (!stabilizeWidth) return value;
    return _CounterSlot(key: ValueKey(index), total: page?.count, child: value);
  }

  @override
  Widget build(BuildContext context) {
    final progress = pages;
    final value = progress == null
        ? _counter(context, null)
        : ValueListenableBuilder<PageProgress?>(
            valueListenable: progress,
            builder: (context, value, _) => _counter(context, value),
          );
    if (!reserveSpace && !stabilizeWidth) return value;
    return Visibility(
      visible: !reserveSpace,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: value,
    );
  }
}

/// Keep the clock on the same line across digit changes. Retain the last
/// measured width during reflow, without displaying a stale page count.
class _CounterSlot extends StatefulWidget {
  const _CounterSlot({super.key, required this.total, required this.child});
  final int? total;
  final Widget child;

  @override
  State<_CounterSlot> createState() => _CounterSlotState();
}

class _CounterSlotState extends State<_CounterSlot> {
  int? _total;
  double _width = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _measure();
  }

  @override
  void didUpdateWidget(_CounterSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.total != null && widget.total != _total) _measure();
  }

  void _measure() {
    final total = widget.total ?? _total;
    if (total == null) return;
    _total = total;
    final painter = TextPainter(
      text: TextSpan(
        text: context.l10n.chapterRatio(total, total),
        style: DefaultTextStyle.of(context).style,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    _width = painter.width.ceilToDouble();
    painter.dispose();
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minWidth: _width),
    child: widget.child,
  );
}

class ReaderChapterEnd extends StatelessWidget {
  const ReaderChapterEnd({
    super.key,
    required this.complete,
    required this.onPressed,
    this.interrupted = false,
    this.interruptedChapter,
    this.retryLocal = false,
    this.title,
    this.fontFamily,
    this.fontFamilyFallback,
    this.comments,
    this.pullHint = false,
  });
  final bool complete, interrupted, pullHint;
  final int? interruptedChapter;
  final bool retryLocal;
  final String? title;
  final String? fontFamily;
  final List<String>? fontFamilyFallback;
  final VoidCallback? comments;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final ink = theme.colorScheme.onSurface;
    final muted = ink.withValues(alpha: .76);
    final chapter = interrupted && !complete ? interruptedChapter : null;
    final retry = chapter != null && retryLocal;
    return Padding(
      padding: const EdgeInsets.only(top: Space.section, bottom: 64),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) ...[
            Center(
              child: SizedBox(
                width: 44,
                child: Divider(color: ink.withValues(alpha: .32)),
              ),
            ),
            const SizedBox(height: Space.lg),
            Icon(Icons.check_circle_rounded, color: muted, size: 28),
            const SizedBox(height: Space.lg),
            Text(
              strings.readerChapterComplete.toUpperCase(),
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                letterSpacing: 2,
                color: muted,
              ),
            ),
            const SizedBox(height: Space.md),
            Text(
              title!,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontFamily: fontFamily,
                fontFamilyFallback: fontFamilyFallback,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
            if (comments != null) ...[
              const SizedBox(height: Space.lg),
              Center(
                child: OutlinedButton.icon(
                  onPressed: comments,
                  icon: const Icon(Icons.rate_review_outlined, size: 18),
                  label: Text(strings.readerComments),
                ),
              ),
            ],
            const SizedBox(height: Space.md),
            Icon(Icons.more_horiz_rounded, color: ink.withValues(alpha: .42)),
            const SizedBox(height: Space.lg),
          ],
          if (interrupted) ...[
            Text(
              chapter == null
                  ? strings.endOfAllLoadedChapters
                  : retry
                  ? strings.readingFlowChapterRetry(chapter + 1)
                  : strings.readingFlowChapterMissing(chapter + 1),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Space.md),
          ],
          if (pullHint && !complete && chapter == null)
            Tooltip(
              message: strings.readerPullNext,
              child: TextButton(
                onPressed: onPressed,
                child: Column(
                  children: [
                    Text(strings.continueReading, textAlign: TextAlign.center),
                    const SizedBox(height: Space.xs),
                    const Icon(Icons.keyboard_arrow_down_rounded),
                  ],
                ),
              ),
            )
          else
            FilledButton.tonal(
              onPressed: onPressed,
              child: Text(
                complete
                    ? strings.bookFinish
                    : retry
                    ? strings.retry
                    : strings.nextChapter,
              ),
            ),
        ],
      ),
    );
  }
}

/// Arm only on a fresh upward drag at the end. Momentum, wheel events,
/// nested scrolling and a drag which merely arrives at the end do not count.
class PullToContinue extends StatefulWidget {
  const PullToContinue({super.key, required this.child, required this.onNext});
  final Widget child;
  final VoidCallback? onNext;

  @override
  State<PullToContinue> createState() => _PullToContinueState();
}

class _PullToContinueState extends State<PullToContinue>
    with WidgetsBindingObserver {
  double? _travel;
  VoidCallback? _advance;
  Object? _pending;
  ModalRoute<dynamic>? _route;

  bool get _enabled =>
      widget.onNext != null &&
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _cancel() {
    _travel = null;
    _advance = null;
    _pending = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route || route?.isCurrent != true) _cancel();
    _route = route;
  }

  @override
  void didUpdateWidget(PullToContinue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onNext == null ||
        _pending != null && widget.onNext != oldWidget.onNext) {
      _cancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _cancel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _scroll(ScrollNotification event) {
    if (event.depth != 0 || event.metrics.axis != Axis.vertical) return false;
    if (event is ScrollStartNotification) {
      _cancel();
      if (_enabled &&
          event.dragDetails != null &&
          event.metrics.extentAfter <= 0.5) {
        _travel = 0;
        // Keep the chapter generation captured by the original callback.
        _advance = widget.onNext;
      }
    } else if (_travel != null) {
      if (event is ScrollEndNotification) {
        final advance = _advance;
        final reached = _travel! >= 72 && event.metrics.extentAfter <= 0.5;
        _cancel();
        if (reached && advance != null && _enabled) {
          final ticket = _pending = Object();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !identical(ticket, _pending)) return;
            _pending = null;
            if (_enabled) advance();
          });
          WidgetsBinding.instance.scheduleFrame();
        }
      } else if (event is OverscrollNotification && event.dragDetails != null) {
        _travel = _travel! + event.overscroll;
      } else if (event is ScrollUpdateNotification &&
          event.dragDetails != null) {
        _travel = _travel! - event.dragDetails!.delta.dy;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _cancel(),
    onPointerCancel: (_) => _cancel(),
    child: NotificationListener<ScrollNotification>(
      onNotification: _scroll,
      child: widget.child,
    ),
  );
}
