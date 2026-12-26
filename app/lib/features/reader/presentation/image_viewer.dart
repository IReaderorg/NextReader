import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart'
    show ScrollCacheExtent, SliverConstraints, SliverGridDelegate, SliverGridGeometry, SliverGridLayout;
import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/reading_bottom_bar.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';

part 'image_page_jump.dart';

typedef _Location = ({int page, bool start, bool end});

/// A seek can jump past unread panels. Pages without source dimensions start
/// with a portrait slot until the visible image supplies its proportions.
class _Strip extends SliverGridDelegate implements SliverGridLayout {
  _Strip(ChapterIllustrations chapter, Size viewport, Map<int, double> learned)
    : width = fitWidth(viewport),
      offsets = List<double>.filled(chapter.images.items.length + 1, 0) {
    for (final (page, item) in chapter.images.items.indexed) {
      final ratio = item.width > 0 && item.height > 0
          ? item.height / item.width
          : learned[page] ?? 4 / 3;
      offsets[page + 1] = offsets[page] + scaledHeight(ratio);
    }
    extent = math.max(0.0, offsets.last - viewport.height);
  }

  _Strip.resize(_Strip previous, double height)
    : width = previous.width,
      offsets = previous.offsets,
      extent = math.max(0.0, previous.offsets.last - height);

  static double fitWidth(Size viewport) => math.min(viewport.width, 960.0);
  final double width;
  final List<double> offsets;
  late final double extent;

  int get count => offsets.length - 1;
  double scaledHeight(double ratio) => (width * ratio).clamp(1.0, 32768.0);
  double height(int page) => offsets[page + 1] - offsets[page];
  double start(int page) => math.min(offsets[page], extent);

  int _pageAt(double pixels) {
    var low = 0;
    var high = count;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (offsets[mid] <= pixels) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }

  // Use one column of exact panel rectangles. The default varied-extent list
  // walks from page zero to find a child, even though we know every offset.
  @override
  SliverGridLayout getLayout(SliverConstraints constraints) => this;

  @override
  bool shouldRelayout(_Strip oldDelegate) => !identical(offsets, oldDelegate.offsets);

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) => _pageAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) => _pageAt(scrollOffset);

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) => SliverGridGeometry(
    scrollOffset: offsets[index],
    crossAxisOffset: 0,
    mainAxisExtent: height(index),
    crossAxisExtent: width,
  );

  @override
  double computeMaxScrollOffset(int childCount) => offsets[childCount];

  ({int first, int last}) visible(double pixels, double viewport) {
    final first = _pageAt(pixels);
    final end = pixels + math.max(0.0, viewport - .001);
    return (first: first, last: end < offsets[first + 1] ? first : _pageAt(end));
  }

  int pageOf(double fraction) =>
      (fraction * count + 1e-9).floor().clamp(0, count - 1);

  _Location location(double pixels, {double? target}) {
    final atEnd = extent - pixels < .5;
    return (
      // The requested page can be one of several short panels visible at the
      // end. Clamping a scroll offset is not a request to finish the chapter.
      page: target != null
          ? pageOf(target)
          : atEnd && extent > .5 ? count - 1 : _pageAt(pixels + .001),
      start: pixels < .5,
      end: atEnd,
    );
  }

  // Store a page and the proportion read within it, independent of screen
  // dimensions. A single tall strip can still resume partway down the image.
  double progress(double pixels, _Location current) {
    if (extent <= .5) return 0;
    if (current.end) return 1;
    if (count == 1) return pixels / extent;
    final page = current.page;
    final part = (pixels - offsets[page]) / height(page);
    return (page + part.clamp(0.0, 1.0)) / count;
  }

  double resume(double progress) {
    if (count == 1 || progress >= 1) return progress * extent;
    final logical = progress * count;
    final page = pageOf(progress);
    return math.min(extent, offsets[page] + math.max(0.0, logical - page) * height(page));
  }

  double remapTop(_Strip previous, double pixels) {
    final page = previous._pageAt(pixels);
    final part = (pixels - previous.offsets[page]) / previous.height(page);
    return math.min(extent, offsets[page] + part * height(page));
  }
}

/// Apply the new offset before the list decides which pages to keep mounted.
/// A jump after layout could discard and request the same visible image again.
class _StripScroll extends ScrollController {
  _StripScroll(double offset)
    : super(initialScrollOffset: offset, keepScrollOffset: false);

  double? anchor;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _StripPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    initialPixels: initialScrollOffset,
    controller: this,
  );
}

class _StripPosition extends ScrollPositionWithSingleContext {
  _StripPosition({
    required super.physics,
    required super.context,
    required super.oldPosition,
    required super.initialPixels,
    required this.controller,
  }) : super(keepScrollOffset: false);

  final _StripScroll controller;

  @override
  bool applyViewportDimension(double viewportDimension) {
    final accepted = super.applyViewportDimension(viewportDimension);
    final offset = controller.anchor;
    if (offset == null) return accepted;
    controller.anchor = null;
    if ((pixels - offset).abs() < .001) return accepted;
    correctPixels(offset);
    return false;
  }
}

/// One chapter uses the same bounded image request queue as illustrated prose.
/// Only the overlay listens to the page number and slider preview.
class ImageChapterViewer extends StatefulWidget {
  const ImageChapterViewer({
    super.key,
    required this.pictures,
    required this.size,
    required this.mode,
    required this.options,
    required this.initialFraction,
    required this.chrome,
    required this.firstChapter,
    required this.lastChapter,
    required this.returnToText,
    required this.onProgress,
    required this.onAction,
    required this.onBoundary,
    required this.onMode,
    required this.onChapters,
    this.onSettings,
    this.followSource,
  });

  final ChapterIllustrations pictures;
  final Size size;
  final String mode;
  final ReaderOptions options;
  final double initialFraction;
  final bool chrome, firstChapter, lastChapter, returnToText;
  final ValueChanged<double> onProgress;
  final ValueChanged<ReadingAction> onAction, onBoundary;
  final ValueChanged<String> onMode;
  final VoidCallback onChapters;
  final VoidCallback? onSettings;
  final bool? followSource;

  @override
  State<ImageChapterViewer> createState() => ImageChapterViewerState();
}

class ImageChapterViewerState extends State<ImageChapterViewer>
    with SingleTickerProviderStateMixin {
  // The reader can recreate its viewer between chapters. Only this route's
  // page storage remembers the choice, independently of reading direction.
  static final _spreadChoice = Object();
  bool _twoPages = false;
  late ScrollController _scroll;
  _Strip? _strip;
  final _learned = <int, double>{};
  bool _needsLayout = false, _layoutQueued = false;
  bool _scrolledToEnd = false;
  final _visible = ValueNotifier<({int first, int last})>((first: 0, last: 0));
  ({int page, double fraction})? _stripPlace;
  final _location = ValueNotifier<_Location>((page: 0, start: true, end: true));
  final _drag = ValueNotifier<double?>(null);
  final _zoom = TransformationController();
  late final AnimationController _zoomMotion;
  Matrix4Tween? _zoomPath;
  final _pointers = <int>{};
  Offset? _doubleTap;
  bool _zoomed = false;
  double? _travel;
  bool _beganAtStart = false, _beganAtEnd = false;
  final _jumpDialog = ImagePageJump();
  final _readingFocus = FocusNode();
  final _panRoom = ValueNotifier<({bool up, bool down})>((up: false, down: false));
  late double _fraction;

  int get _count => widget.pictures.images.items.length;
  bool get _rtl => widget.mode == 'rtl';
  bool _roomForPair(Size size) =>
      _count >= 3 && size.width >= Space.tablet && size.width > size.height;
  bool get _canPair => widget.mode != 'webtoon' && _roomForPair(widget.size);
  bool get _paired => _twoPages && _canPair;

  // Only PageView uses spread indices. Persist, seek and bookmark individual
  // logical pages, including the second page of an already visible spread.
  int _spread(int page) => _paired ? (page + 1) ~/ 2 : page;
  int _first(int spread) => _paired && spread > 0 ? 2 * spread - 1 : spread;
  int _last(int spread) =>
      _paired ? math.min(2 * spread, _count - 1) : spread;

  bool get _locked => _zoomed || _pointers.length > 1;
  bool get _animate =>
      widget.options.animate && !MediaQuery.disableAnimationsOf(context);

  bool _unknownSize(int page) {
    final item = widget.pictures.images.items[page];
    return item.width <= 0 || item.height <= 0;
  }

  @override
  void initState() {
    super.initState();
    _twoPages = PageStorage.maybeOf(context)?.readState(
      context,
      identifier: _spreadChoice,
    ) == true;
    _zoom.addListener(_zoomChanged);
    _zoomMotion = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
    )..addListener(() {
      final path = _zoomPath;
      if (path == null) return;
      _zoom.value = path.transform(Curves.easeOutCubic.transform(_zoomMotion.value));
    });
    _configure(widget.initialFraction);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      // The enclosing reader already autofocuses. Only take over from an
      // ancestor so a focused toolbar or an open drawer keeps keyboard input.
      if (_readingFocus.ancestors.contains(FocusManager.instance.primaryFocus)) {
        _readingFocus.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(ImageChapterViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.pictures != widget.pictures;
    final switched =
        (oldWidget.mode == 'webtoon') != (widget.mode == 'webtoon');
    if (changed || switched) {
      _reconfigure(changed: changed, switched: switched);
      return;
    }
    if (_twoPages && _strip == null &&
        _roomForPair(oldWidget.size) != _roomForPair(widget.size)) {
      _resizeSpread(oldWidget);
      return;
    }
    final flipped = _paired && oldWidget.mode != widget.mode;
    if (oldWidget.size == widget.size && !flipped) return;
    _zoomMotion.stop();
    // Keep the mounted decoder and the active request across rotation, bar
    // insets and desktop resizes. PageController already preserves the page.
    if (_strip != null) {
      _reflow();
    } else {
      _pagedWindow();
    }
    if (_zoomed && !oldWidget.size.isEmpty && !widget.size.isEmpty) {
      final matrix = _zoom.value;
      final scale = matrix.getMaxScaleOnAxis();
      var left = matrix.storage[12] * widget.size.width / oldWidget.size.width;
      if (flipped) {
        // Keep the zoomed panel under the viewport center when the two
        // physical sides trade places. The picture itself is never mirrored.
        final spread = _spread(_location.value.page);
        final first = _first(spread);
        final last = _last(spread);
        if (first != last) {
          final width = widget.size.width;
          final center = (width / 2 - left) / scale;
          final oldLeft = _rtl ? first : last;
          final oldRight = _rtl ? last : first;
          final split = (width + _panelWidth(oldLeft) - _panelWidth(oldRight)) / 2;
          final shift = center < split
              ? _panelWidth(oldRight) + Space.xs
              : -_panelWidth(oldLeft) - Space.xs;
          left = (left - shift * scale).clamp((1 - scale) * width, 0.0);
        }
      }
      _zoom.value = Matrix4.diagonal3Values(scale, scale, 1)
        ..setTranslationRaw(
          left,
          matrix.storage[13] * widget.size.height / oldWidget.size.height,
          0,
        );
    }
  }

  void _toggleSpreads() {
    if (!_canPair) return;
    setState(() {
      _twoPages = !_twoPages;
      _reconfigure();
    });
    PageStorage.maybeOf(context)?.writeState(
      context,
      _twoPages,
      identifier: _spreadChoice,
    );
  }

  // When rotation adds or removes a page, keep the same part of the drawing
  // under the viewport center. Changing direction never mirrors the artwork.
  void _resizeSpread(ImageChapterViewer oldWidget) {
    final before = oldWidget.size;
    final after = widget.size;
    if (!_zoomed || before.isEmpty || after.isEmpty) {
      _reconfigure();
      return;
    }
    final matrix = _zoom.value;
    final scale = matrix.getMaxScaleOnAxis();
    final center = (before.width / 2 - matrix.storage[12]) / scale;
    var page = _location.value.page;
    var relative = center / before.width;
    if (!_paired && page > 0) {
      final first = page.isOdd ? page : page - 1;
      if (first + 1 < _count) {
        final rtl = oldWidget.mode == 'rtl';
        final left = rtl ? first + 1 : first;
        final right = rtl ? first : first + 1;
        final split = (before.width + _panelWidth(left, before) -
            _panelWidth(right, before)) / 2;
        if ((center - split).abs() > Space.xs / 2) {
          page = center < split ? left : right;
        }
        final width = _panelWidth(page, before);
        final start = page == left ? split - Space.xs / 2 - width : split + Space.xs / 2;
        relative = ((center - start) / width).clamp(0.0, 1.0);
      }
    }
    final previous = _location.value.page;
    if (page != previous) {
      _stripPlace = null;
      _fraction = page / (_count - 1);
    }
    _reconfigure();
    var x = relative * after.width;
    final spread = _spread(page);
    final first = _first(spread);
    final last = _last(spread);
    if (first != last) {
      final width = _panelWidth(page);
      final inset = (after.width - _panelWidth(first) - _panelWidth(last) - Space.xs) / 2;
      final left = (page == first) != _rtl;
      x = (left ? inset : after.width - inset - width) + relative * width;
    }
    _zoom.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(
        (after.width / 2 - x * scale).clamp((1 - scale) * after.width, 0.0),
        matrix.storage[13] * after.height / before.height,
        0,
      );
    if (page != previous) {
      final active = _scroll;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && active == _scroll && _location.value.page == page) {
          widget.onProgress(_fraction);
        }
      });
    }
  }

  void _reconfigure({bool changed = false, bool switched = false}) {
    final old = _scroll;
    old.removeListener(_scrolled);
    old.removeListener(_pagedWindow);
    if (changed) {
      _dismissJump();
      _learned.clear();
      _stripPlace = null;
    } else if (switched && _strip != null) {
      _stripPlace = (page: _location.value.page, fraction: _fraction);
    }
    _needsLayout = false;
    _drag.value = null;
    _travel = null;
    _pointers.clear();
    _resetZoom();
    _configure(
      changed ? widget.initialFraction : _fraction,
      page: switched && !changed ? _location.value.page : null,
    );
    final active = _scroll;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
      if (switched && mounted && active == _scroll) {
        widget.onProgress(_fraction);
      }
    });
  }

  void _configure(double saved, {int? page}) {
    _fraction = saved.clamp(0.0, 1.0);
    _scrolledToEnd = false;
    if (widget.mode == 'webtoon') {
      final strip = _Strip(widget.pictures, widget.size, _learned);
      _strip = strip;
      if (page != null) {
        final savedPlace = _stripPlace;
        _fraction = savedPlace?.page == page ? savedPlace!.fraction : page / _count;
      }
      final offset = strip.resume(_fraction);
      _location.value = strip.location(offset, target: _fraction);
      _visible.value = strip.visible(offset, widget.size.height);
      _scroll = _StripScroll(offset)..addListener(_scrolled);
    } else {
      _strip = null;
      final initial = page ?? (_fraction * (_count - 1)).round();
      _location.value = _pagedLocation(initial);
      if (page != null && _count > 1) _fraction = page / (_count - 1);
      final spread = _spread(initial);
      _visible.value = (first: _first(spread), last: _last(spread));
      _scroll = PageController(initialPage: spread, keepPage: false)
        ..addListener(_pagedWindow);
    }
  }

  void Function(int, double)? _aspectListener(int page) {
    if (!_unknownSize(page) || _learned.containsKey(page)) return null;
    final active = _scroll;
    return (ordinal, ratio) {
      if (mounted && active == _scroll && ordinal == page) {
        _learnAspect(page, ratio);
      }
    };
  }

  void _learnAspect(int page, double ratio) {
    final strip = _strip;
    if (_learned.containsKey(page) || !ratio.isFinite || ratio <= 0) return;
    _learned[page] = ratio;
    if (strip == null) return;
    if ((strip.scaledHeight(ratio) - strip.height(page)).abs() < .5) return;
    _needsLayout = true;
    _queueLayout();
  }

  void _queueLayout() {
    if (!_needsLayout || _layoutQueued) return;
    _layoutQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutQueued = false;
      if (!mounted || !_needsLayout || _strip == null) return;
      // Reflow once per batch of decoded panels, never during a gesture.
      // Gesture and scroll completion wake deferred work without polling.
      if (_pointers.isNotEmpty ||
          _zoomed ||
          _drag.value != null ||
          !_scroll.hasClients ||
          _scroll.position.isScrollingNotifier.value) {
        return;
      }
      setState(_reflow);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _reflow() {
    final old = _strip!;
    final next = !_needsLayout && _Strip.fitWidth(widget.size) == old.width
        ? _Strip.resize(old, widget.size.height)
        : _Strip(widget.pictures, widget.size, _learned);
    // At the estimated end of an unmeasured strip, the first visible line
    // can still belong to an earlier panel. Do not skip newly revealed
    // content when the last image grows. Explicit End and resume remain exact.
    if (_needsLayout && _scrolledToEnd && _fraction == 1) {
      final top = next.remapTop(old, old.extent);
      if (next.extent - top >= .5) {
        _scrolledToEnd = false;
        final target = next.progress(top, next.location(top));
        _fraction = target;
        final controller = _scroll;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && controller == _scroll && _fraction == target) {
            widget.onProgress(target);
          }
        });
      }
    }
    _needsLayout = false;
    final offset = next.resume(_fraction);
    (_scroll as _StripScroll).anchor = offset;
    _location.value = next.location(offset, target: _fraction);
    _strip = next;
    _stripWindow(next, offset);
  }

  _Location _pagedLocation(int page) => (
    page: page,
    start: page == 0,
    end: _spread(page) == _spread(_count - 1),
  );

  @override
  void dispose() {
    _dismissJump();
    _scroll.dispose();
    _zoomMotion.dispose();
    _zoom.dispose();
    _readingFocus.dispose();
    _panRoom.dispose();
    _visible.dispose();
    _location.dispose();
    _drag.dispose();
    super.dispose();
  }

  void _record(double value) {
    if (_fraction == value) return;
    _fraction = value;
    widget.onProgress(value);
  }

  void _scrolled() {
    final strip = _strip;
    if (strip == null || strip.extent <= .5 || !_scroll.hasClients) return;
    final pixels = _scroll.offset.clamp(0.0, strip.extent);
    final current = strip.location(pixels);
    _scrolledToEnd = current.end;
    _stripWindow(strip, pixels);
    _location.value = current;
    _record(strip.progress(pixels, current));
  }

  void _stripWindow(_Strip strip, double offset) {
    // InteractiveViewer transforms the list after layout. Hidden panels must
    // not occupy a read lane just because the sliver still has them mounted.
    final matrix = _zoom.value;
    final scale = math.max(1.0, matrix.getMaxScaleOnAxis());
    final height = widget.size.height;
    final visible = height / scale;
    final top = offset + (-matrix.storage[13] / scale).clamp(0.0, height - visible);
    final last = _visible.value;
    if (last.first == last.last && last.first < strip.count &&
        strip.offsets[last.first] <= top &&
        top + visible <= strip.offsets[last.first + 1]) {
      return;
    }
    _visible.value = strip.visible(top, visible);
  }

  double _panelWidth(int page, [Size? viewport]) {
    final size = viewport ?? widget.size;
    final half = (size.width - Space.xs) / 2;
    if (_unknownSize(page)) return half;
    final item = widget.pictures.images.items[page];
    return math.min(half, size.height * item.width / item.height);
  }

  void _pagedWindow() {
    final controller = _scroll;
    if (controller is! PageController || !controller.hasClients ||
        !controller.position.hasContentDimensions || widget.size.isEmpty) return;
    final page = controller.page;
    if (page == null) return;
    // Logical reading order is the same in both directions. Only the
    // departing and entering spreads can intersect a horizontal viewport.
    final width = widget.size.width;
    final position = page.clamp(0.0, _spread(_count - 1).toDouble());
    final nearest = position.round();
    if ((position - nearest).abs() * width < .5) {
      _visible.value = (first: _first(nearest), last: _last(nearest));
      return;
    }
    final departing = position.floor();
    final entering = departing + 1;
    var first = _first(departing);
    var last = _last(entering);
    final cut = (position - departing) * width;
    if (first < _last(departing)) {
      final left = _panelWidth(first);
      final right = _panelWidth(first + 1);
      final inset = (width - left - Space.xs - right) / 2;
      if (cut >= inset + left) first++;
      if (cut >= width - inset) first++;
    }
    if (last > _first(entering)) {
      final left = _panelWidth(last - 1);
      final right = _panelWidth(last);
      final inset = (width - left - Space.xs - right) / 2;
      if (cut <= inset + left + Space.xs) last--;
      if (cut <= inset) last--;
    }
    _visible.value = (first: first, last: last);
  }

  void _changedPage(int spread) {
    if (_paired && _spread(_location.value.page) == spread) return;
    _selectPage(_first(spread));
  }

  void _selectPage(int page) {
    if (_stripPlace?.page != page) _stripPlace = null;
    _location.value = _pagedLocation(page);
    if (_count > 1) _record(page / (_count - 1));
  }

  void _resetZoom() {
    _zoomMotion.stop();
    if (_zoomed || !_zoom.value.isIdentity()) _zoom.value = Matrix4.identity();
  }

  void _zoomChanged() {
    final scroll = _scroll;
    final strip = _strip;
    if (strip != null && scroll is _StripScroll && scroll.hasClients) {
      _stripWindow(strip, scroll.anchor ?? scroll.offset.clamp(0.0, strip.extent));
    }
    final scale = _zoom.value.getMaxScaleOnAxis();
    final active = scale > 1.001;
    final top = -_zoom.value.storage[13];
    _panRoom.value = (
      up: active && top > .5,
      down: active && (scale - 1) * widget.size.height - top > .5,
    );
    if (active == _zoomed) return;
    setState(() => _zoomed = active);
    if (!active) _queueLayout();
  }

  double get _widthScale {
    if (_strip != null || _paired || widget.size.isEmpty) return 1;
    final page = _location.value.page;
    final item = widget.pictures.images.items[page];
    final ratio = _unknownSize(page) ? _learned[page] : item.height / item.width;
    if (ratio == null) return 1;
    return widget.size.width * ratio / widget.size.height;
  }

  void _toggleZoom([Offset? point]) {
    final size = widget.size;
    if (size.isEmpty || _pointers.length > 1) return;
    if (_zoomed) {
      _moveZoom(Matrix4.identity());
      return;
    }
    final fit = _widthScale;
    final toWidth = point == null && fit > 1.15;
    final scale = fit.clamp(toWidth ? 1.0 : 2.0, 4.0);
    final center = point ?? Offset(size.width / 2, toWidth ? 0 : size.height / 2);
    _moveZoom(Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw((1 - scale) * center.dx, (1 - scale) * center.dy, 0));
  }

  void _adjustZoom(double factor) {
    if (_pointers.isNotEmpty || widget.size.isEmpty) return;
    final matrix = _zoom.value;
    final scale = matrix.getMaxScaleOnAxis();
    final next = (scale * factor).clamp(1.0, 4.0);
    double offset(double length, double current) =>
        (length / 2 + (current - length / 2) * next / scale)
            .clamp((1 - next) * length, 0.0);
    _moveZoom(Matrix4.diagonal3Values(next, next, 1)
      ..setTranslationRaw(
        offset(widget.size.width, matrix.storage[12]),
        offset(widget.size.height, matrix.storage[13]),
        0,
      ));
  }

  void _moveZoom(Matrix4 target) {
    _zoomMotion.stop();
    if (!_animate) {
      _zoom.value = target;
      return;
    }
    _zoomPath = Matrix4Tween(begin: Matrix4.copy(_zoom.value), end: target);
    _zoomMotion.forward(from: 0);
  }

  void _pointer(int id, bool down) {
    final locked = _locked;
    if (down) {
      _zoomMotion.stop();
      _pointers.add(id);
    } else {
      _pointers.remove(id);
      if (_pointers.isEmpty) _queueLayout();
    }
    if (_locked != locked) {
      _travel = null;
      setState(() {});
    }
  }

  void _tap(TapUpDetails details) {
    _readingFocus.requestFocus();
    if (_zoomed || _strip != null || widget.size.width <= 0) {
      widget.onAction(ReadingAction.controls);
      return;
    }
    final x = details.localPosition.dx / widget.size.width;
    final options = widget.options.copyWith(mode: ReadingMode.paged);
    widget.onAction(options.tap(_rtl ? 1 - x : x));
  }

  /// Restore a semantic page location, including the offset inside a tall
  /// page. The slider intentionally seeks to page boundaries instead.
  void restore(double fraction) {
    if (!_scroll.hasClients) return;
    final strip = _strip;
    if (strip == null) {
      seek(fraction);
    } else {
      _resetZoom();
      _jumpInStrip(strip, fraction.clamp(0.0, 1.0));
    }
  }

  void _jumpInStrip(_Strip strip, double fraction, {int? pageStart}) {
    _scrolledToEnd = false;
    final offset = pageStart == null
        ? strip.resume(fraction)
        : strip.start(pageStart);
    final scroll = _scroll as _StripScroll;
    scroll.anchor = null;
    // A clamped target can refer to an earlier panel in the same viewport.
    // Publish that exact page even for a no-op pixel jump.
    scroll.removeListener(_scrolled);
    try {
      scroll.jumpTo(offset);
    } finally {
      scroll.addListener(_scrolled);
    }
    _location.value = strip.location(offset, target: fraction);
    _visible.value = strip.visible(offset, widget.size.height);
    _record(fraction);
  }

  void seek(double value, {bool startOfPage = false}) {
    if (!_scroll.hasClients) return;
    _resetZoom();
    final page = (value * (_count - 1)).round().clamp(0, _count - 1);
    final strip = _strip;
    if (strip == null) {
      if (_paired) _selectPage(page);
      (_scroll as PageController).jumpToPage(_spread(page));
    } else {
      final exact = _count == 1 || (!startOfPage && value == 1);
      _jumpInStrip(
        strip,
        exact ? value : page / _count,
        pageStart: exact ? null : page,
      );
    }
  }

  void _dismissJump() => _jumpDialog.dismiss();

  Future<void> _jumpToPage() async {
    final host = ModalRoute.of(context);
    if (_count < 2 || !_scroll.hasClients || _drag.value != null ||
        _jumpDialog.active || host == null || !host.isCurrent) return;
    final pictures = widget.pictures;
    final count = _count;
    final number = _location.value.page + 1;
    final result = await _jumpDialog.show(context, current: number, total: count);
    if (!mounted || !identical(pictures, widget.pictures)) return;
    if (result == null || count != _count || !host.isCurrent) return;
    // Both the slider and dialog target logical pages. In particular, page
    // N is the top of the last panel, not the bottom of a long strip.
    seek((result - 1) / (count - 1), startOfPage: true);
    _queueLayout();
  }

  void step(bool forward) {
    if (!_scroll.hasClients || _pointers.length > 1 || _jumpDialog.active) return;
    final strip = _strip;
    final room = _panRoom.value;
    if (forward ? room.down : room.up) {
      // Read the magnified viewport before leaving this page. In a strip
      // the underlying list takes over once the transformed edge is reached.
      final matrix = _zoom.value;
      final height = widget.size.height;
      final y = (matrix.storage[13] + (forward ? -.85 : .85) * height)
          .clamp((1 - matrix.getMaxScaleOnAxis()) * height, 0.0);
      _moveZoom(Matrix4.copy(matrix)..setTranslationRaw(matrix.storage[12], y, 0));
      return;
    }
    final current = _location.value;
    if (forward ? current.end : current.start) {
      _resetZoom();
      if (forward && _paired) _record(1);
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
      return;
    }
    const duration = Duration(milliseconds: 220);
    if (strip != null) {
      _zoomMotion.stop();
      final visible = _scroll.position.viewportDimension /
          _zoom.value.getMaxScaleOnAxis();
      final delta = visible * (forward ? .85 : -.85);
      final next = (_scroll.offset + delta).clamp(0.0, strip.extent);
      if (_animate) {
        unawaited(
          _scroll.animateTo(next, duration: duration, curve: Curves.easeOutCubic),
        );
      } else {
        _scroll.jumpTo(next);
      }
    } else {
      _resetZoom();
      final controller = _scroll as PageController;
      final next = _spread(current.page) + (forward ? 1 : -1);
      if (_animate) {
        unawaited(
          controller.animateToPage(
            next,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
      } else {
        controller.jumpToPage(next);
      }
    }
  }

  bool _onScroll(ScrollNotification event) {
    if (event.depth == 0 && event is ScrollEndNotification) _queueLayout();
    if (event.depth != 0 || _locked) {
      _travel = null;
      return false;
    }
    final metrics = event.metrics;
    if (event is ScrollStartNotification) {
      _beganAtStart = metrics.extentBefore < .5;
      _beganAtEnd = metrics.extentAfter < .5;
      _travel = event.dragDetails != null &&
              (_beganAtStart || _beganAtEnd)
          ? 0
          : null;
    } else if (_travel != null && event is OverscrollNotification &&
        event.dragDetails != null) {
      _travel = _travel! + event.overscroll;
    } else if (_travel != null && event is ScrollEndNotification) {
      final distance = _travel!;
      _travel = null;
      final forward = distance > 0;
      // Reaching the final panel during a fling is never a request to open
      // another chapter. Only accept a new drag from that same boundary.
      final stillAtEdge = forward
          ? _beganAtEnd && metrics.extentAfter < .5
          : _beganAtStart && metrics.extentBefore < .5;
      if (distance.abs() >= 72 && stillAtEdge) {
        final active = _scroll;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && active == _scroll && !_locked) step(forward);
        });
      }
    }
    return false;
  }

  Widget _pagedContent(BuildContext context, int spread) {
    final first = _first(spread);
    final last = _last(spread);
    if (first == last) {
      return widget.pictures.page(
        first,
        zoomable: true,
        visibleWindow: _visible,
        onAspect: _aspectListener(first),
      );
    }

    Widget panel(int page) {
      return SizedBox(
        width: _panelWidth(page),
        child: Semantics(
          container: true,
          sortKey: OrdinalSortKey(page.toDouble()),
          label: context.l10n.imageReaderPage(page + 1, _count),
          child: widget.pictures.page(
            page,
            zoomable: true,
            visibleWindow: _visible,
            alignment: (page == first) != _rtl ? Alignment.centerRight : Alignment.centerLeft,
            onAspect: _aspectListener(page),
          ),
        ),
      );
    }

    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
        children: [panel(first), const SizedBox(width: Space.xs), panel(last)],
      ),
    );
  }

  Widget _pages(BuildContext context) {
    final physics = _locked
        ? const NeverScrollableScrollPhysics()
        : const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
    final strip = _strip;
    if (strip == null) {
      return PageView.builder(
        key: ObjectKey(_scroll),
        controller: _scroll as PageController,
        reverse: _rtl != (Directionality.of(context) == TextDirection.rtl),
        physics: physics,
        itemCount: _spread(_count - 1) + 1,
        onPageChanged: _changedPage,
        itemBuilder: _pagedContent,
      );
    }
    return Center(
      child: SizedBox(
        width: strip.width,
        child: GridView.builder(
          key: ObjectKey(_scroll),
          controller: _scroll,
          padding: EdgeInsets.zero,
          physics: physics,
          gridDelegate: strip,
          scrollCacheExtent: const ScrollCacheExtent.pixels(Space.target * 2),
          addAutomaticKeepAlives: false,
          itemCount: _count,
          itemBuilder: (_, page) => widget.pictures.page(
            page,
            zoomable: true,
            strip: true,
            visibleWindow: _visible,
            onAspect: _aspectListener(page),
          ),
        ),
      ),
    );
  }

  Widget _pageActions(int page, String label) => LayoutBuilder(
    builder: (context, box) {
      final s = context.l10n;
      final unit = MediaQuery.textScalerOf(context).scale(14);
      // The bar may be inset in landscape or a narrow desktop pane. Keep
      // the counter and chapters visible and fold only the tools that don't fit.
      final counterWidth = math.max(Space.target * 2, unit * 7 + Space.md);
      final moreZoom = box.maxWidth < Space.target * 3 + counterWidth;
      final moreSettings = widget.onSettings != null &&
          box.maxWidth < Space.target * 4 + counterWidth;
      final overflow = moreZoom || moreSettings;
      final longLabel = box.maxWidth > 420 && box.maxWidth > Space.target * 4 + unit * 15;
      final fit = _widthScale;
      final zoom = _zoomed
          ? s.artDetailResetZoom
          : fit > 1.15 && fit <= 4
          ? s.readingFlowFitWidth
          : s.artDetailZoomIn;
      final modes = {
        'ltr': s.imageReaderLtr,
        'rtl': s.imageReaderRtl,
        'webtoon': s.imageReaderWebtoon,
      };
      final icon = switch (widget.mode) {
        'rtl' => Icons.swipe_left_rounded,
        'webtoon' => Icons.view_day_outlined,
        _ => Icons.swipe_right_rounded,
      };
      final counter = Text(
        longLabel || _paired ? label : s.chapterRatio(page, _count),
        semanticsLabel: label,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelLarge,
      );
      return Row(
        children: [
          IconButton(
            key: const Key('reader-chapters'),
            tooltip: s.chapters,
            onPressed: widget.onChapters,
            icon: const Icon(Icons.format_list_bulleted_rounded),
          ),
          Expanded(
            child: _count == 1 ? counter : CallbackShortcuts(
              // Space normally turns a page in the reader. A focused button
              // should keep its usual keyboard activation instead.
              bindings: {const SingleActivator(LogicalKeyboardKey.space): _jumpToPage},
              child: Tooltip(
                message: s.imageReaderJump,
                excludeFromSemantics: true,
                child: TextButton(
                  key: const Key('reader-image-jump'),
                  onPressed: _jumpToPage,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, Space.target),
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                  ),
                  child: Semantics(
                    excludeSemantics: true,
                    label: s.imageReaderJump,
                    value: s.imageReaderPage(page, _count),
                    hint: _paired ? label : null,
                    child: counter,
                  ),
                ),
              ),
            ),
          ),
          if (!moreZoom)
            IconButton(
              tooltip: zoom,
              onPressed: _toggleZoom,
              icon: Icon(_zoomed ? Icons.zoom_out_map_rounded : Icons.zoom_in_rounded),
            ),
          PopupMenuButton<String>(
            tooltip: overflow
                ? s.readerActions
                : [s.imageReaderMode, modes[widget.mode]].whereType<String>().join(' · '),
            icon: overflow ? const Icon(Icons.more_vert_rounded)
                : Icon(icon, semanticLabel: modes[widget.mode]),
            onSelected: (choice) {
              switch (choice) {
                case 'one-page':
                case 'two-pages':
                  if (_paired != (choice == 'two-pages')) _toggleSpreads();
                case 'zoom-in':
                  _adjustZoom(1.25);
                case 'zoom-out':
                  _adjustZoom(.8);
                case 'zoom':
                  _toggleZoom();
                case 'settings':
                  widget.onSettings?.call();
                default:
                  widget.onMode(choice);
              }
            },
            itemBuilder: (_) => [
              if (widget.followSource case final automatic?)
                CheckedPopupMenuItem(
                  value: 'source',
                  checked: automatic,
                  child: Text(s.imageReaderSourceLayout),
                ),
              for (final entry in modes.entries)
                CheckedPopupMenuItem(
                  value: entry.key,
                  checked: widget.followSource != true && entry.key == widget.mode,
                  child: Text(entry.value),
                ),
              if (_canPair) ...[
                const PopupMenuDivider(),
                CheckedPopupMenuItem(
                  value: 'one-page',
                  checked: !_paired,
                  child: Text(s.readingFlowSinglePage),
                ),
                CheckedPopupMenuItem(
                  value: 'two-pages',
                  checked: _paired,
                  child: Text(s.imageReaderTwoPages),
                ),
              ],
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'zoom-in',
                enabled: _zoom.value.getMaxScaleOnAxis() < 4,
                child: Text(s.artDetailZoomIn),
              ),
              if (_zoomed)
                PopupMenuItem(value: 'zoom-out', child: Text(s.artDetailZoomOut)),
              if (moreZoom && (_zoomed || fit > 1.15 && fit <= 4))
                PopupMenuItem(value: 'zoom', child: Text(zoom)),
              if (moreSettings) PopupMenuItem(value: 'settings', child: Text(s.readerSettings)),
            ],
          ),
          if (!moreSettings && widget.onSettings != null)
            IconButton(
              onPressed: widget.onSettings,
              tooltip: s.readerSettings,
              icon: const Icon(Icons.tune_rounded),
            ),
        ],
      );
    },
  );

  Widget _controls(BuildContext context) {
    final s = context.l10n;
    final single = _count == 1;
    return ReadingBottomBar(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          _location,
          _panRoom,
          _drag,
        ]),
        builder: (context, _) {
          final current = _location.value;
          final value =
              _drag.value ?? (single ? _fraction : current.page / (_count - 1));
          int number(double fraction) => (fraction * (_count - 1)).round() + 1;
          final page = number(value);
          final spread = _spread(page - 1);
          final first = _first(spread);
          final last = _last(spread);
          final label = first != last && _drag.value == null
              ? s.imageReaderSpread(first + 1, last + 1, _count)
              : s.imageReaderPage(page, _count);
          final room = _panRoom.value;
          final atStart = current.start && !room.up;
          final atEnd = current.end && !room.down;
          final next = !atEnd
              ? (_strip != null || room.down ? s.imageReaderScreenDown
                  : _paired ? s.imageReaderNextSpread : s.nextPage)
              : !widget.lastChapter
              ? s.nextChapter
              : widget.returnToText
              ? s.imageReaderText
              : s.bookFinish;
          final previous = atStart
              ? s.previousChapter
              : _strip != null || room.up
              ? s.imageReaderScreenUp
              : _paired
              ? s.imageReaderPreviousSpread
              : s.imageReaderPrevious;
          final direction = _strip == null
              ? (_rtl ? TextDirection.rtl : TextDirection.ltr)
              : Directionality.of(context);
          final scrub = !single || !(current.start && current.end);
          Widget slider(double at) => Slider(
            key: const Key('reader-image-pages'),
            value: at,
            divisions: !single && _count <= 40 ? _count - 1 : null,
            semanticFormatterCallback: (v) => single
                ? s.readerProgressPercent((v * 100).round())
                : s.imageReaderPage(number(v), _count),
            onChanged: (v) => _drag.value = v,
            onChangeEnd: (v) {
              _drag.value = null;
              seek(v, startOfPage: true);
              _queueLayout();
            },
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _pageActions(page, label),
              Directionality(
                textDirection: direction,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: previous,
                      onPressed: atStart && widget.firstChapter
                          ? null
                          : () => step(false),
                      icon: Icon(_strip == null && !room.up
                          ? Icons.arrow_back_rounded
                          : Icons.arrow_upward_rounded),
                    ),
                    if (scrub) ...[
                      Expanded(
                        child: single && _strip != null
                            ? ListenableBuilder(
                                listenable: _scroll,
                                builder: (context, _) {
                                  final position = _drag.value ?? _fraction;
                                  return Row(
                                    children: [
                                      Expanded(child: slider(position)),
                                      ExcludeSemantics(
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(maxWidth: 64),
                                          child: Text(
                                            s.readerProgressPercent((position * 100).round()),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(context).textTheme.labelMedium,
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              )
                            : slider(value),
                      ),
                      IconButton(
                        tooltip: next,
                        onPressed: () => step(true),
                        icon: Icon(
                          atEnd && widget.lastChapter
                              ? (widget.returnToText
                                  ? Icons.subject_rounded
                                  : Icons.done_rounded)
                              : _strip == null && !room.down
                              ? Icons.arrow_forward_rounded
                              : Icons.arrow_downward_rounded,
                        ),
                      ),
                    ] else
                      Expanded(
                        child: TextButton(
                          onPressed: () => step(true),
                          child: Text(next, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (_count > 1)
        const SingleActivator(LogicalKeyboardKey.keyG): _jumpToPage,
      for (final key in [
        LogicalKeyboardKey.equal,
        LogicalKeyboardKey.numpadAdd,
        LogicalKeyboardKey.plus,
      ])
        SingleActivator(key): () => _adjustZoom(1.25),
      const SingleActivator(LogicalKeyboardKey.equal, shift: true):
          () => _adjustZoom(1.25),
      const SingleActivator(LogicalKeyboardKey.plus, shift: true):
          () => _adjustZoom(1.25),
      for (final key in [
        LogicalKeyboardKey.minus,
        LogicalKeyboardKey.numpadSubtract,
      ])
        SingleActivator(key): () => _adjustZoom(.8),
      const SingleActivator(LogicalKeyboardKey.digit0): _resetZoom,
      const SingleActivator(LogicalKeyboardKey.numpad0): _resetZoom,
      if (_zoomed) ...{
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => step(false),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => step(true),
      },
    },
    child: Focus(
      focusNode: _readingFocus,
      autofocus: true,
      child: _viewport(context),
    ),
  );

  Widget _viewport(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Listener(
        onPointerDown: (event) => _pointer(event.pointer, true),
        onPointerCancel: (event) => _pointer(event.pointer, false),
        onPointerUp: (event) => _pointer(event.pointer, false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: _tap,
          onDoubleTapDown: (details) => _doubleTap = details.localPosition,
          onDoubleTap: () => _toggleZoom(_doubleTap),
          child: InteractiveViewer(
            transformationController: _zoom,
            minScale: 1,
            maxScale: 4,
            panEnabled: _zoomed,
            scaleEnabled: _locked || _strip == null,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: _pages(context),
            ),
          ),
        ),
      ),
      if (widget.chrome)
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: _controls(context),
        ),
    ],
  );
}
