import 'package:nextreader/design/motion.dart';

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';

import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';
import 'pagination.dart';

typedef PageProgress = ({int page, int count, double fraction});
typedef _Measure = ({
  String text,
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

/// PageView owns horizontal gestures. The current text offset survives layout changes
/// even when a new font or viewport changes page numbers.
class PagedChapter extends StatefulWidget {
  const PagedChapter({
    super.key,
    required this.content,
    this.pictures,
    required this.initialFraction,
    required this.transitions,
    required this.onProgress,
    this.onPartialProgress,
    this.canTurn,
    required this.onBoundary,
  });
  final ChapterBody content;
  final ChapterIllustrations? pictures;
  final double initialFraction;
  final bool transitions;
  final ValueChanged<PageProgress> onProgress;
  // The final page count is unknown during measurement. A null value clears
  // the old counter without changing the saved location.
  final ValueChanged<double?>? onPartialProgress;
  final ValueChanged<ReadingAction> onBoundary;
  final bool Function()? canTurn;
  @override
  State<PagedChapter> createState() => PagedChapterState();
}

class PagedChapterState extends State<PagedChapter> {
  _Measure? _measure;
  Future<ChapterPages>? _layout;
  ChapterPages? _pages;
  PageController? _controller;
  int _page = 0;
  int? _offset, _picture;
  double? _anchor;
  int _shownCount = 0;
  bool _pendingSeek = false;
  bool _pendingForward = false;
  bool _jumping = false;
  int? _turnTarget;
  final _windows = <int, ChapterBody>{};
  double _overscroll = 0;
  int _revision = 0;
  int _turnRevision = 0;

  int? get _followOffset {
    final content = widget.content;
    final focus = content.focus;
    if (!content.followFocus || focus == null || !focus.isValid ||
        focus.end <= focus.start || focus.end > content.text.length) {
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

  void _follow(int offset) {
    _turnRevision++;
    _turnTarget = null;
    _pendingForward = false;
    _finger = null;
    _overscroll = 0;
    _offset = offset;
    _picture = null;
    _anchor = _focusFraction(offset);
    _pendingSeek = true;
  }

  void _cancelSeek() {
    if (!_pendingSeek) return;
    _pendingSeek = false;
    final pages = _controller == null ? null : _pages;
    _offset = pages?.range(_page).start;
    _picture = pages?.imageAt(_page);
    _anchor = widget.initialFraction;
  }

  @override
  void didUpdateWidget(PagedChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.content, oldWidget.content)) _windows.clear();
    final offset = _followOffset;
    if (_pendingSeek && _offset != null && offset == null) {
      // Speech stopped following before the requested page was measured.
      _cancelSeek();
    }
    if (offset == null ||
        (oldWidget.content.followFocus &&
            widget.content.focus == oldWidget.content.focus) ||
        oldWidget.content.text != widget.content.text) {
      return;
    }
    // A new spoken passage changes the target, not the measured typography.
    _follow(offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _followOffset != offset || _offset != offset) return;
      _applySeek();
    });
  }

  @override
  void dispose() {
    _revision++;
    _controller?.dispose();
    super.dispose();
  }

  int _position(double fraction) =>
      (widget.content.text.length * fraction.clamp(0.0, 1.0)).round();

  void _changed(int page, {bool reflow = false}) {
    final pages = _pages;
    if (pages == null || page >= pages.count || _jumping) return;
    if (!reflow && (_pendingSeek || widget.canTurn?.call() == false)) return;
    _page = page;
    final start = pages.range(page).start;
    // Keep the exact anchor through repeated toolbar, font and viewport changes.
    // Only an intentional page turn should replace it with a new page boundary.
    if (!reflow) {
      _pendingSeek = false;
      if (_turnTarget == null) _pendingForward = false;
      _anchor = null;
      _offset = start;
      _picture = pages.imageAt(page);
    }
    final fraction = _anchor ??= pages.complete && pages.count == 1
        ? widget.initialFraction
        : widget.pictures != null
        ? pages.illustratedFraction(page)
        : pages.complete && page == pages.count - 1
        ? 1.0
        : start / widget.content.text.length;
    if (!pages.complete) {
      widget.onPartialProgress?.call(fraction);
      if (_shownCount < pages.count && _page + 2 >= _shownCount) {
        setState(() {});
      }
      return;
    }
    widget.onProgress((page: page, count: pages.count, fraction: fraction));
  }

  int? _target(ChapterPages pages) {
    if (_picture case final ordinal?) {
      return pages.includesImage(ordinal) ? pages.pageForImage(ordinal) : null;
    }
    if (_offset case final position?) {
      return pages.includesOffset(position) ? pages.pageAt(position) : null;
    }
    final fraction = _anchor ?? widget.initialFraction;
    if (widget.pictures != null) {
      return pages.includesIllustratedFraction(fraction)
          ? pages.illustratedPage(fraction)
          : null;
    }
    final position = _position(fraction);
    return pages.includesOffset(position) ? pages.pageAt(position) : null;
  }

  void seek(double value) {
    _turnRevision++;
    _offset = _picture = null;
    _anchor = value.clamp(0, 1);
    _pendingForward = false;
    _pendingSeek = true;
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
        !_controller!.position.hasContentDimensions) return;
    _pendingSeek = false;
    final interrupt = _turnTarget != null ||
        _controller!.position.isScrollingNotifier.value ||
        _controller!.page != target;
    _turnTarget = null;
    if (_page != target || interrupt) {
      _jumping = true;
      try {
        _controller!.jumpToPage(target);
      } finally {
        _jumping = false;
      }
    }
    _changed(target, reflow: true);
  }

  /// Discard unfinished gestures and queued turns while preserving the
  /// measured pages and any explicit search or spoken-passage target.
  void pauseTurns() {
    final request = ++_turnRevision;
    _pendingForward = false;
    _turnTarget = null;
    _overscroll = 0;
    _finger = null;
    _moving = false;
    final controller = _controller;
    if (controller == null || controller.positions.length != 1) return;
    final position = controller.position;
    if (!position.isScrollingNotifier.value &&
        (!position.hasContentDimensions || controller.page == _page)) return;
    // Route and lifecycle notifications may arrive during a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || request != _turnRevision || controller != _controller ||
          controller.positions.length != 1 || _pendingSeek) {
        return;
      }
      _jumping = true;
      try {
        controller.jumpToPage(_page);
      } finally {
        _jumping = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> step(bool forward) async {
    if (widget.canTurn?.call() == false) {
      _pendingForward = false;
      return;
    }
    final pages = _pages;
    final controller = _controller;
    if (pages == null || controller == null || !controller.hasClients) return;
    final request = ++_turnRevision;
    _pendingForward = false;
    _cancelSeek();
    final turning = _turnTarget;
    final target = (turning ?? _page) + (forward ? 1 : -1);
    if (target >= _shownCount && (!pages.complete || target < pages.count)) {
      _pendingForward = true;
      if (target < pages.count) _publish(pages);
    } else if (target < 0 || target >= pages.count) {
      if (turning != null) return;
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
    } else if (turning != null) {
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
        if (request == _turnRevision && controller == _controller &&
            _turnTarget == target) {
          _turnTarget = null;
        }
      }
    } else {
      controller.jumpToPage(target);
    }
  }

  void _arrange(_Measure measure) {
    if (_measure == measure) return;
    final pictures = measure.pictures;
    final sameContent =
        _measure?.text == measure.text && _measure?.pictures == pictures;
    final resizing = sameContent &&
        _measure?.size != measure.size &&
        _pages?.complete != true;
    if (!sameContent) {
      _picture = null;
      final offset = _followOffset;
      if (offset == null) {
        _offset = null;
        _anchor = widget.initialFraction;
        _pendingSeek = false;
      } else {
        _follow(offset);
      }
    }
    _measure = measure;
    final revision = ++_revision;
    final old = _controller;
    _windows.clear();
    _pages = null;
    _controller = null;
    _turnTarget = null;
    _shownCount = 0;
    _pendingForward = false;
    _finger = null;
    _overscroll = 0;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _layout = _paginate(measure, revision, resizing: resizing);
  }

  Future<ChapterPages> _paginate(
    _Measure measure,
    int revision, {
    required bool resizing,
  }) async {
    // Only coalesce a resize that interrupted an unfinished layout. The
    // first layout and a single resize of a measured chapter start at once.
    if (resizing) {
      await Future<void>.delayed(const Duration(milliseconds: 48));
      if (revision != _revision) throw const PaginationCancelled();
    }
    final pictures = measure.pictures;
    final result = await paginateChapter(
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
      cancelled: () => revision != _revision,
      onPartial: (pages) {
        if (mounted && revision == _revision) _publish(pages);
      },
    );
    if (mounted && revision == _revision) _publish(result);
    return result;
  }

  void _publish(ChapterPages pages) {
    final first = _pages == null;
    final opening = _controller == null;
    _pages = pages;
    if (first && !pages.complete) widget.onPartialProgress?.call(null);
    if (opening) {
      final target = _target(pages);
      if (target == null) return;
      _page = target;
      _pendingSeek = false;
      _controller = PageController(initialPage: target, keepPage: false);
    } else if (!pages.complete &&
        !_pendingForward &&
        (!_pendingSeek || _target(pages) == null) &&
        _page + 2 < _shownCount) {
      // Grow the visible list only near its measured edge. Distant layout
      // batches should never rebuild selectable text under the reader.
      return;
    }
    setState(() {});
    final revision = _revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _revision) return;
      if (_pendingSeek) {
        _applySeek();
      } else if (_pendingForward && _page + 1 < _shownCount) {
        unawaited(step(true));
      } else if (pages.complete || (opening && _pages?.complete == false)) {
        _changed(_page, reflow: true);
      }
    });
  }

  // SelectableText may claim horizontal gestures before PageView. Fall back
  // only for an immediate one-finger swipe that the pager did not start.
  PointerDownEvent? _finger;
  bool _moving = false;

  void _down(PointerDownEvent event) {
    if (widget.canTurn?.call() == false) return;
    _turnRevision++;
    _turnTarget = null;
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
    unawaited(step((delta.dx < 0) != rtl));
  }

  bool _edge(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null && widget.canTurn?.call() != false) {
        _cancelSeek();
      }
      _finger = null;
      _overscroll = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _overscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      if (_overscroll.abs() > 60) {
        final forward = _overscroll > 0;
        final revision = _revision;
        final turn = _turnRevision;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || revision != _revision || turn != _turnRevision) return;
          unawaited(step(forward));
        });
      }
      _overscroll = 0;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = Size(box.maxWidth.clamp(1.0, 680.0), box.maxHeight);
      _arrange((
        text: widget.content.text,
        pictures: widget.pictures,
        style: ChapterBody.styleOf(context),
        spacing: ChapterBody.spacingOf(context),
        paragraphIndent:
            ReadingScope.maybeOf(context)?.readerOptions.paragraphIndent ?? 0,
        bionic: ChapterBody.bionicOf(context),
        align: ChapterBody.alignmentOf(context),
        size: size,
        direction: widget.content.directionOf(context),
        scaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      ));
      return FutureBuilder<ChapterPages>(
        future: _layout,
        builder: (context, snapshot) {
          if (_controller == null &&
              snapshot.connectionState != ConnectionState.done) {
            return const Center(child: LoadingSpinner());
          }
          if ((snapshot.connectionState == ConnectionState.done &&
                  snapshot.hasError) ||
              _controller == null) {
            return SingleChildScrollView(
              child: widget.pictures?.flow(widget.content) ?? widget.content,
            );
          }
          final pages = _pages!;
          _shownCount = pages.count;
          return Listener(
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _up,
            onPointerCancel: (_) => _finger = null,
            child: NotificationListener<ScrollNotification>(
              onNotification: _edge,
              child: PageView.builder(
                controller: _controller,
                physics: const ClampingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                itemCount: pages.count,
                onPageChanged: _changed,
                itemBuilder: (context, page) {
                  final image = pages.imageAt(page);
                  if (image != null) return widget.pictures!.page(image);
                  // Keep only this window and its neighbors. Controls and
                  // partial page counts need not reshape unchanged prose.
                  _windows.removeWhere((i, _) => (i - page).abs() > 1);
                  return SingleChildScrollView(
                    primary: false,
                    child: _windows.putIfAbsent(
                      page,
                      () => widget.content.window(pages.range(page)),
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
