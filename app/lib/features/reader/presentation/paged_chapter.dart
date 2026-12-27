import 'package:nextreader/design/motion.dart';

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../domain/bilingual.dart';
import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';
import 'image_page_jump.dart';
import 'pagination.dart';

part 'bilingual_paging.dart';

typedef PageProgress = ({int page, int count, double fraction});
typedef _Measure = ({
  String text,
  BilingualRows? rows,
  TextStyle? caption,
  ChapterIllustrations? pictures,
  TextStyle style,
  double spacing,
  int paragraphIndent,
  bool bionic,
  TextAlign align,
  Size size,
  TextDirection direction,
  TextScaler scaler,
  Locale? locale,
});

bool _sameLayout(_Measure previous, _Measure next) =>
    previous == next ||
    (previous.size == next.size &&
        previous.rows == next.rows &&
        (previous.caption == next.caption ||
            (previous.caption ?? previous.style).compareTo(
                  next.caption ?? next.style,
                ) !=
                RenderComparison.layout) &&
        previous.spacing == next.spacing &&
        previous.paragraphIndent == next.paragraphIndent &&
        previous.bionic == next.bionic &&
        previous.align == next.align &&
        previous.direction == next.direction &&
        previous.scaler == next.scaler &&
        previous.locale == next.locale &&
        previous.pictures == next.pictures &&
        previous.text == next.text &&
        previous.style.compareTo(next.style) != RenderComparison.layout);

/// PageView owns horizontal gestures. The current text offset survives layout changes
/// even when a new font or viewport changes page numbers.
class PagedChapter extends StatefulWidget {
  const PagedChapter({
    super.key,
    required this.content,
    this.pictures,
    this.rows,
    this.buildPairPage,
    required this.initialFraction,
    required this.transitions,
    required this.onProgress,
    this.onPartialProgress,
    this.onFirstLayout,
    this.canTurn,
    required this.onBoundary,
  }) : assert((rows == null) == (buildPairPage == null)),
       assert(rows == null || pictures == null);
  final ChapterBody content;
  final ChapterIllustrations? pictures;
  final BilingualRows? rows;
  final Widget Function(BuildContext, BilingualPage)? buildPairPage;
  final double initialFraction;
  final bool transitions;
  final ValueChanged<PageProgress> onProgress;
  // The final page count is unknown during measurement. A null value clears
  // the old counter without changing the saved location.
  final ValueChanged<double?>? onPartialProgress;
  // The reader can reveal a usable prefix before the full count is known.
  final VoidCallback? onFirstLayout;
  final ValueChanged<ReadingAction> onBoundary;
  final bool Function()? canTurn;
  @override
  State<PagedChapter> createState() => PagedChapterState();
}

class PagedChapterState extends State<PagedChapter> {
  _Measure? _measure;
  (_Measure, _PageLayout)? _previous;
  Future<_PageLayout>? _layout;
  _PageLayout? _pages;
  PageController? _controller;
  int _page = 0;
  int? _offset, _picture;
  double? _anchor;
  int _shownCount = 0;
  // A distant match can take several layout batches to reach. Keep the
  // visible anchor intact if the query changes or a drag cancels the seek.
  ({int? offset, double fraction})? _seekTarget;
  bool get _pendingSeek => _seekTarget != null;
  int? _queuedPage;
  int _remainingTurns = 0;
  int? _publishRevision;
  bool _jumping = false;
  bool _presented = false;
  bool get hasFirstLayout => _presented;
  int? _turnTarget;
  final _windows = <int, ChapterBody>{};
  double _overscroll = 0;
  int? _edgePage;
  bool _beganAtEnd = false;
  int _revision = 0;
  int _turnRevision = 0;
  final _pageDialog = ImagePageJump();
  bool Function()? _jumpCurrent;

  int? get _followOffset {
    if (widget.rows != null) return null;
    final content = widget.content;
    final focus = content.focus;
    if (!content.followFocus ||
        focus == null ||
        !focus.isValid ||
        focus.end <= focus.start ||
        focus.end > content.text.length) {
      return null;
    }
    return focus.start;
  }

  // Use the same display units as ChapterPages. Pictures at the exact
  // boundary precede the spoken text, including consecutive illustrations.
  double _focusFraction(int offset) {
    final length = widget.content.text.length;
    final pictures = widget.pictures;
    if (pictures == null) return offset / length;
    final count = pictures.images.items.length;
    var low = 0;
    var high = count;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (pictures.offsetOf(mid) <= offset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final last = length + count - 1;
    return last > 0 ? (offset + low) / last : 0;
  }

  void _clearTurns() {
    _turnRevision++;
    _turnTarget = null;
    _queuedPage = null;
    _remainingTurns = 0;
    _edgePage = null;
    _finger = null;
    _moving = false;
    _overscroll = 0;
  }

  void _follow(int offset) {
    _cancelPageJump();
    _clearTurns();
    _seekTarget = (offset: offset, fraction: _focusFraction(offset));
  }

  void _commitSeek() {
    final target = _seekTarget;
    if (target == null) return;
    _offset = target.offset;
    _picture = null;
    _anchor = target.fraction;
    _seekTarget = null;
  }

  @override
  void didUpdateWidget(PagedChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_jumpCurrent?.call() == false) _cancelPageJump();
    if (!identical(widget.content, oldWidget.content)) _windows.clear();
    final offset = _followOffset;
    if (offset == null && _seekTarget?.offset != null) _seekTarget = null;
    if (offset == null ||
        (oldWidget.content.followFocus &&
            widget.content.focus == oldWidget.content.focus) ||
        oldWidget.content.text != widget.content.text) {
      return;
    }
    // A new spoken passage changes the target, not the measured typography.
    _follow(offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _followOffset != offset ||
          _seekTarget?.offset != offset) {
        return;
      }
      _applySeek();
    });
  }

  @override
  void dispose() {
    _cancelPageJump();
    _revision++;
    _controller?.dispose();
    super.dispose();
  }

  int _position(double fraction) =>
      (widget.content.text.length * fraction.clamp(0.0, 1.0)).round();

  double _fractionAt(_PageLayout pages, int page) {
    if (pages.complete && pages.count == 1) return widget.initialFraction;
    if (widget.pictures != null) return pages.prose!.illustratedFraction(page);
    if (pages.complete && page == pages.count - 1) return 1.0;
    return pages.pairs?[page].fraction ??
        pages.prose!.range(page).start / widget.content.text.length;
  }

  void _anchorPage(_PageLayout pages, int page) {
    final range = pages.prose?.range(page);
    final focus = _followOffset;
    // Returning to a highlighted passage must survive the next reflow,
    // even if its old page began several paragraphs earlier.
    if (range != null &&
        focus != null &&
        range.start <= focus &&
        focus < range.end) {
      _offset = focus;
      _picture = null;
      _anchor = _focusFraction(focus);
      return;
    }
    _offset = range?.start;
    _picture = pages.prose?.imageAt(page);
    _anchor = _fractionAt(pages, page);
  }

  void _changed(int page, {bool reflow = false}) {
    final pages = _pages;
    if (pages == null || page >= pages.count || _jumping) return;
    if (!reflow && (_pendingSeek || widget.canTurn?.call() == false)) return;
    _page = page;
    // Keep the exact anchor through repeated toolbar, font and viewport changes.
    // Only an intentional page turn should replace it with a new page boundary.
    if (!reflow) _anchorPage(pages, page);
    final fraction = _anchor ??= _fractionAt(pages, page);
    if (!pages.complete) {
      widget.onPartialProgress?.call(fraction);
      if (_shownCount < pages.count && _page + 2 >= _shownCount) {
        setState(() {});
      }
      return;
    }
    widget.onProgress((page: page, count: pages.count, fraction: fraction));
  }

  int? _target(_PageLayout layout) {
    final pages = layout.prose;
    final seek = _seekTarget;
    final fraction = seek?.fraction ?? _anchor ?? widget.initialFraction;
    if (pages == null) return layout.pairAt(fraction);
    final ordinal = _picture;
    if (seek == null && ordinal != null) {
      return pages.includesImage(ordinal) ? pages.pageForImage(ordinal) : null;
    }
    final offset = seek == null ? _offset : seek.offset;
    if (offset != null) {
      return pages.includesOffset(offset) ? pages.pageAt(offset) : null;
    }
    if (widget.pictures != null) {
      return pages.includesIllustratedFraction(fraction)
          ? pages.illustratedPage(fraction)
          : null;
    }
    final position = _position(fraction);
    return pages.includesOffset(position) ? pages.pageAt(position) : null;
  }

  void seek(double value) {
    _cancelPageJump();
    _clearTurns();
    _seekTarget = (offset: null, fraction: value.clamp(0.0, 1.0).toDouble());
    _applySeek();
  }

  void _applySeek() {
    if (!_pendingSeek) return;
    final pages = _pages;
    if (pages == null) return;
    final target = _target(pages);
    if (target == null) return;
    if (_controller == null || target >= _shownCount) {
      _publish(pages);
      return;
    }
    if (_controller!.positions.length != 1 ||
        !_controller!.position.hasContentDimensions) {
      return;
    }
    _commitSeek();
    final interrupt =
        _turnTarget != null ||
        _controller!.position.isScrollingNotifier.value ||
        _controller!.page != target;
    _turnTarget = null;
    if (_page != target || interrupt) {
      _jumpSilently(_controller!, target);
    }
    _changed(target, reflow: true);
  }

  void _jumpSilently(PageController controller, int page) {
    _jumping = true;
    try {
      controller.jumpToPage(page);
    } finally {
      _jumping = false;
    }
  }

  void _cancelPageJump() {
    _jumpCurrent = null;
    _pageDialog.dismiss();
  }

  /// [current] guards the chapter, edition and privacy session even while
  /// the dialog itself covers the reader and temporarily suspends turns.
  Future<void> jumpToPage({required bool Function() current}) async {
    final pages = _pages;
    final controller = _controller;
    if (!mounted ||
        _jumpCurrent != null ||
        pages == null ||
        !pages.complete ||
        pages.count < 2 ||
        controller == null) {
      return;
    }
    final revision = _revision;
    final from = _page;
    final host = ModalRoute.of(context);
    final canTurn = widget.canTurn;
    bool owns() => mounted && revision == _revision && current();
    bool ready() =>
        owns() &&
        _page == from &&
        controller == _controller &&
        _shownCount == pages.count &&
        !_pendingSeek &&
        _turnTarget == null &&
        _queuedPage == null &&
        _finger == null &&
        !_jumping &&
        _publishRevision == null &&
        controller.positions.length == 1 &&
        controller.position.hasContentDimensions &&
        !controller.position.isScrollingNotifier.value &&
        host?.isCurrent == true &&
        host == ModalRoute.of(context) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        canTurn?.call() != false &&
        widget.canTurn?.call() != false;
    if (!ready()) return;

    _jumpCurrent = owns;
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed && _jumpCurrent == owns) {
          _cancelPageJump();
        }
      },
    );
    try {
      final number = await _pageDialog.show(
        context,
        current: from + 1,
        total: pages.count,
        textChapter: true,
      );
      if (number == null ||
          number == from + 1 ||
          number < 1 ||
          number > pages.count ||
          _jumpCurrent != owns) {
        return;
      }
      // The parent restores its route visibility in didChangeDependencies.
      await WidgetsBinding.instance.endOfFrame;
      if (_jumpCurrent != owns || !ready()) return;
      _turnRevision++;
      _edgePage = null;
      _overscroll = 0;
      // Page boundaries need not be evenly spaced, even in plain prose.
      _jumpSilently(controller, number - 1);
      _changed(number - 1);
    } finally {
      lifecycle.dispose();
      if (_jumpCurrent == owns) _jumpCurrent = null;
    }
  }

  /// Discard unfinished gestures and queued turns while preserving the
  /// measured pages and any explicit search or spoken-passage target.
  void pauseTurns() {
    _clearTurns();
    final request = _turnRevision;
    final controller = _controller;
    if (controller == null || controller.positions.length != 1) return;
    final position = controller.position;
    if (!position.isScrollingNotifier.value &&
        (!position.hasContentDimensions || controller.page == _page)) {
      return;
    }
    // Route and lifecycle notifications may arrive during a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          request != _turnRevision ||
          controller != _controller ||
          controller.positions.length != 1 ||
          _pendingSeek) {
        return;
      }
      _jumpSilently(controller, _page);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> step(bool forward) async {
    if (widget.canTurn?.call() == false) {
      _queuedPage = null;
      return;
    }
    if (_jumpCurrent != null) _cancelPageJump();
    final pages = _pages;
    final controller = _controller;
    if (pages == null ||
        controller == null ||
        controller.positions.length != 1) {
      return;
    }
    _seekTarget = null;
    final turning = _turnTarget;
    final queued = _queuedPage;
    final target = (queued ?? turning ?? _page) + (forward ? 1 : -1);
    if (target >= _shownCount && (!pages.complete || target < pages.count)) {
      // Keep the intended destination even across multiple measurement
      // batches. An opposite key press can retract an unshown turn.
      _queuedPage = target;
      if (target < pages.count) _publish(pages);
      return;
    }
    if (target < 0 || target >= pages.count) {
      if (turning != null || queued != null) return;
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
      return;
    }
    final request = ++_turnRevision;
    _queuedPage = null;
    if (turning != null || queued != null) {
      // A repeated key press before the animation midpoint should advance
      // from the requested page instead of replaying the same transition.
      _turnTarget = null;
      controller.jumpToPage(target);
    } else if (widget.transitions && !MediaQuery.disableAnimationsOf(context)) {
      _turnTarget = target;
      try {
        await controller.animateToPage(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      } finally {
        if (request == _turnRevision &&
            controller == _controller &&
            _turnTarget == target) {
          _turnTarget = null;
        }
      }
    } else {
      controller.jumpToPage(target);
    }
  }

  // PageView reports a turn at its midpoint. Before discarding the old
  // layout, project an explicit destination through its measured text/image
  // boundary. A drag has no requested target and keeps its visible page.
  int _projectTurn(_PageLayout? pages) {
    if (_pendingSeek || widget.canTurn?.call() == false) return 0;
    final requested = _queuedPage ?? _turnTarget;
    if (requested == null ||
        pages == null ||
        pages.count == 0 ||
        _controller == null) {
      return _remainingTurns;
    }
    final measured = requested.clamp(0, pages.count - 1);
    if (measured != _page) _anchorPage(pages, measured);
    // Never reuse an absolute page number across different line breaks.
    return pages.complete ? 0 : requested - measured;
  }

  // Motion can change without invalidating any line metrics. Finish just
  // the outstanding turn after layout, unless another input superseded it.
  void _settleTurn(int target) {
    final request = _turnRevision;
    final controller = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          request != _turnRevision ||
          _turnTarget != target ||
          controller == null ||
          controller != _controller ||
          controller.positions.length != 1 ||
          !controller.position.hasContentDimensions ||
          _pendingSeek ||
          widget.canTurn?.call() == false) {
        return;
      }
      _turnTarget = null;
      _jumpSilently(controller, target);
      if (target != _page) _changed(target);
    });
  }

  void _arrange(_Measure measure) {
    final previous = _measure;
    if (previous != null && _sameLayout(previous, measure)) {
      final turn = _turnTarget;
      if (turn != null &&
          (!widget.transitions || MediaQuery.disableAnimationsOf(context))) {
        _settleTurn(turn);
      }
      return;
    }
    _cancelPageJump();
    final pages = _pages;
    final sameContent =
        previous != null &&
        previous.rows == measure.rows &&
        previous.text == measure.text &&
        previous.pictures == measure.pictures;
    final remaining = sameContent ? _projectTurn(pages) : 0;
    _clearTurns();
    _remainingTurns = remaining;
    final cached = _previous;
    final reuse =
        sameContent && cached != null && _sameLayout(cached.$1, measure)
        ? cached.$2
        : null;
    if (!sameContent) {
      _previous = null;
      _offset = _picture = null;
      _anchor = widget.initialFraction;
      _seekTarget = null;
      final offset = _followOffset;
      if (offset != null) _follow(offset);
    } else if (pages != null && pages.complete) {
      // One reversible rotation or typography change. Keep only the measured
      // edges of this chapter, never widgets, painters or unfinished prefixes.
      _previous = pages.count <= 8192 ? (_measure!, pages) : null;
    }
    _measure = measure;
    final revision = ++_revision;
    final old = _controller;
    _windows.clear();
    _pages = null;
    _controller = null;
    _shownCount = 0;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old.dispose();
        if (mounted && revision == _revision && _pages == null) {
          widget.onPartialProgress?.call(null);
        }
      });
    }
    _layout = _paginate(
      measure,
      revision,
      interrupted: sameContent && pages?.complete != true,
      reuse: reuse,
    );
  }

  Future<_PageLayout> _paginate(
    _Measure measure,
    int revision, {
    required bool interrupted,
    required _PageLayout? reuse,
  }) async {
    if (reuse != null) {
      await Future<void>.value();
      if (revision != _revision) throw const PaginationCancelled();
      _publish(reuse);
      return reuse;
    }
    // Let an initial read start immediately. Coalesce only further changes
    // that interrupt a reflow, including rapid type-size adjustments.
    if (interrupted) {
      await Future<void>.delayed(const Duration(milliseconds: 48));
      if (revision != _revision) throw const PaginationCancelled();
    }
    final pictures = measure.pictures;
    bool cancelled() => revision != _revision;
    if (measure.rows != null) {
      if (!mounted) throw const PaginationCancelled();
      final result = await _paginatePairs(
        context,
        measure,
        cancelled: cancelled,
        publish: _publish,
      );
      if (!cancelled()) _publish(result);
      return result;
    }
    final result = _PageLayout.single(
      await paginateChapter(
        text: measure.text,
        imageOffsets: pictures == null
            ? const []
            : List.generate(pictures.images.items.length, pictures.offsetOf),
        style: measure.style,
        paragraphSpace: measure.spacing,
        paragraphIndent: measure.paragraphIndent,
        bionic: measure.bionic,
        viewport: measure.size,
        direction: measure.direction,
        scaler: measure.scaler,
        alignment: measure.align,
        locale: measure.locale,
        cancelled: cancelled,
        onPartial: (pages) {
          if (!cancelled()) _publish(_PageLayout.single(pages));
        },
      ),
    );
    if (mounted && revision == _revision) _publish(result);
    return result;
  }

  void _publish(_PageLayout pages) {
    final first = _pages == null;
    final opening = _controller == null;
    _pages = pages;
    if (first && !pages.complete) widget.onPartialProgress?.call(null);
    if (opening) {
      final target = _target(pages);
      if (target == null) return;
      _page = target;
      _commitSeek();
      if (_remainingTurns > 0) {
        _queuedPage = target + _remainingTurns;
        _remainingTurns = 0;
      }
      _controller = PageController(initialPage: target, keepPage: false);
    } else if (!pages.complete &&
        _queuedPage == null &&
        (!_pendingSeek || _target(pages) == null) &&
        _page + 2 < _shownCount) {
      // Grow the visible list only near its measured edge. Distant layout
      // batches should never rebuild selectable text under the reader.
      return;
    }
    final revision = _revision;
    if (_publishRevision == revision) return;
    _publishRevision = revision;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision) return;
      _publishRevision = null;
      final complete = _pages!.complete;
      if (_pendingSeek) {
        _applySeek();
        return;
      }
      if (_queuedPage case final requested?) {
        final controller = _controller!;
        // A held key can run past the actual end. Stop on the last measured
        // page and require a fresh action before leaving the chapter.
        if (complete || requested < _shownCount) _queuedPage = null;
        if (widget.canTurn?.call() == false) {
          _queuedPage = null;
        } else if (controller.positions.length == 1 && _shownCount > 0) {
          final target = requested.clamp(0, _shownCount - 1);
          if (target != _page || _turnTarget != null) {
            _turnRevision++;
            _turnTarget = null;
            _jumpSilently(controller, target);
            if (target != _page) {
              _changed(target);
              return;
            }
          }
        }
      }
      if (complete || opening) {
        _changed(_page, reflow: true);
      }
    });
  }

  // SelectableText may claim horizontal gestures before PageView. Fall back
  // only for an immediate one-finger swipe that the pager did not start.
  PointerDownEvent? _finger;
  bool _moving = false;

  bool get _atLastPage =>
      _pages?.complete == true && _page == _pages!.count - 1;

  void _swipe(bool forward, bool beganAtEnd) {
    // A provisional edge may become the real end while the finger is
    // down. Turning into another chapter requires a fresh swipe there.
    if (forward && !beganAtEnd && _atLastPage) return;
    unawaited(step(forward));
  }

  void _down(PointerDownEvent event) {
    if (widget.canTurn?.call() == false) return;
    if (_jumpCurrent != null) _cancelPageJump();
    _turnRevision++;
    _turnTarget = null;
    _queuedPage = null;
    _beganAtEnd = _atLastPage;
    _moving = false;
    _finger = event.kind == PointerDeviceKind.touch && _finger == null
        ? event
        : null;
  }

  void _move(PointerMoveEvent event) {
    final down = _finger;
    if (down == null || down.pointer != event.pointer || _moving) return;
    final delta = event.position - down.position;
    if (delta.distance < 12) return;
    if (event.timeStamp - down.timeStamp > const Duration(milliseconds: 380) ||
        delta.dx.abs() < delta.dy.abs() * 2) {
      _finger = null;
    } else {
      _moving = true;
    }
  }

  void _up(PointerUpEvent event) {
    final down = _finger;
    _finger = null;
    if (down == null || !_moving || down.pointer != event.pointer) return;
    final delta = event.position - down.position;
    if (delta.dx.abs() < 60 || delta.dx.abs() < 2 * delta.dy.abs()) return;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    _swipe((delta.dx < 0) != rtl, _beganAtEnd);
  }

  bool _edge(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      _edgePage = null;
      if (notification.dragDetails != null && widget.canTurn?.call() != false) {
        _queuedPage = null;
        _seekTarget = null;
        if (_finger == null) _beganAtEnd = _atLastPage;
        if (_page == 0 || _page == _shownCount - 1) _edgePage = _page;
      }
      _finger = null;
      _overscroll = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _overscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      // Reaching an edge in a long swipe is not a second page turn.
      final origin = _edgePage;
      _edgePage = null;
      if (origin == _page && _overscroll.abs() > 60) {
        final forward = _overscroll > 0;
        final beganAtEnd = _beganAtEnd;
        final revision = _revision;
        final turn = _turnRevision;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              revision != _revision ||
              turn != _turnRevision ||
              origin != _page ||
              _pendingSeek) {
            return;
          }
          _swipe(forward, beganAtEnd);
        });
      }
      _overscroll = 0;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final rows = widget.rows;
      final maxWidth = rows == null ? 680.0 : 1360.0 + Space.lg;
      final size = Size(box.maxWidth.clamp(1.0, maxWidth), box.maxHeight);
      _arrange((
        text: widget.content.text,
        rows: rows,
        caption: rows == null ? null : Theme.of(context).textTheme.labelMedium,
        pictures: widget.pictures,
        style: ChapterBody.styleOf(context),
        spacing: ChapterBody.spacingOf(context),
        // Paired cells render plain prose. Changes to single-column spans
        // must not discard the paired page edges or interrupt a turn.
        paragraphIndent: rows == null
            ? ReadingScope.maybeOf(context)?.readerOptions.paragraphIndent ?? 0
            : 0,
        bionic: rows == null && ChapterBody.bionicOf(context),
        align: ChapterBody.alignmentOf(context),
        size: size,
        direction: rows == null
            ? widget.content.directionOf(context)
            : Directionality.of(context),
        scaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      ));
      return FutureBuilder<_PageLayout>(
        future: _layout,
        builder: (context, snapshot) {
          if (_controller == null &&
              snapshot.connectionState != ConnectionState.done) {
            if (!_presented && widget.onFirstLayout != null) {
              return const SizedBox.shrink();
            }
            return const Center(child: LoadingSpinner());
          }
          if (!_presented) {
            _presented = true;
            if (widget.onFirstLayout != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) widget.onFirstLayout?.call();
              });
            }
          }
          if ((snapshot.connectionState == ConnectionState.done &&
                  snapshot.hasError) ||
              _controller == null) {
            if (rows != null) {
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) =>
                    widget.buildPairPage!(context, (
                      start: index,
                      end: index + 1,
                      original: null,
                      translated: null,
                      stacked: true,
                    )),
              );
            }
            return SingleChildScrollView(
              child: widget.pictures?.flow(widget.content) ?? widget.content,
            );
          }
          final pages = _pages!;
          final controller = _controller!;
          // Advance through highlights as pages are built. A new delegate
          // starts its own cursor without retaining another chapter index.
          late final window = widget.content.sequentialWindows();
          _shownCount = pages.count;
          return Listener(
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: (_) => _finger = null,
            child: NotificationListener<ScrollNotification>(
              onNotification: (event) =>
                  controller == _controller && _edge(event),
              child: PageView.builder(
                key: ObjectKey(controller),
                controller: controller,
                physics: const ClampingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                itemCount: pages.count,
                onPageChanged: (page) {
                  if (controller == _controller && page != _page) {
                    _changed(page);
                  }
                },
                itemBuilder: (context, page) {
                  if (pages.pairs case final pairs?) {
                    final pair = pairs[page].page;
                    return SingleChildScrollView(
                      primary: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (pair.stacked)
                            Padding(
                              padding: const EdgeInsets.only(bottom: Space.sm),
                              child: Text(
                                context.l10n.readingFlowPagedBilingualNarrow,
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                            ),
                          widget.buildPairPage!(context, pair),
                        ],
                      ),
                    );
                  }
                  final image = pages.prose!.imageAt(page);
                  if (image != null) return widget.pictures!.page(image);
                  // Keep only this window and its neighbors. Controls and
                  // partial page counts need not reshape unchanged prose.
                  _windows.removeWhere((i, _) => (i - page).abs() > 1);
                  return SingleChildScrollView(
                    primary: false,
                    child: _windows.putIfAbsent(
                      page,
                      () => window(pages.prose!.range(page)),
                    ),
                  );
                },
              ),
            ),
          );
        },
      );
    },
  );
}
