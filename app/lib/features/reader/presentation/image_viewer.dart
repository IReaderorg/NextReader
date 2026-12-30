import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/rendering.dart'
    show
        ScrollCacheExtent,
        SliverConstraints,
        SliverGridDelegate,
        SliverGridGeometry,
        SliverGridLayout;
import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart' show sheet;
import 'package:omnira/design/motion.dart' show activeMotion;
import 'package:omnira/design/reading_bottom_bar.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart' show ReadingPreferences;

import '../../library/domain/library.dart' show ImageBookLayout;
import '../../preferences/presentation/reader_controls.dart'
    show ReaderOptionSlider, savePreference;
import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';
import 'image_page_jump.dart';
import 'reader_appearance_controls.dart' show ReaderColorChoice;

export 'image_page_jump.dart' show ImagePageJump;

part 'image_display_sheet.dart';
part 'image_page_fit.dart';
part 'image_spread_layout.dart';

typedef _Location = ({int page, bool start, bool end});
const _preloadAhead = 2;

Map<String, String> _imageModes(AppStrings s) => {
  'ltr': s.imageReaderLtr,
  'rtl': s.imageReaderRtl,
  'webtoon': s.imageReaderWebtoon,
};

typedef _ToolPages = ({int first, int last});
typedef _PageToolChoice = ({
  ScrollController controller,
  String mode,
  int focus,
  _ToolPages pages,
  int page,
});

/// A seek can jump past unread panels. Pages without source dimensions start
/// with a portrait slot until the visible image supplies its proportions.
class _Strip extends SliverGridDelegate implements SliverGridLayout {
  _Strip(
    ChapterIllustrations chapter,
    Size viewport,
    Map<int, double> learned,
    int padding,
    this.gap,
    this.rightFirst,
    this.turn, {
    required bool trimmed,
  }) : width = fitWidth(viewport, padding),
       requests = chapter.requests,
       offsets = List<double>.filled(chapter.images.items.length + 1, 0) {
    for (final (page, item) in chapter.images.items.indexed) {
      // Stored dimensions are only an estimate for a cropped preview.
      final ratio =
          learned[page] ??
          (item.width > 0 && item.height > 0
              ? item.height / item.width
              : 4 / 3);
      offsets[page + 1] =
          offsets[page] +
          scaledHeight(ratio, estimate: trimmed && !learned.containsKey(page)) +
          _gapAfter(page);
    }
    extent = math.max(0.0, offsets.last - viewport.height);
  }

  _Strip.resize(_Strip previous, double height, this.rightFirst, this.turn)
    : width = previous.width,
      gap = previous.gap,
      requests = previous.requests,
      offsets = previous.offsets,
      extent = math.max(0.0, previous.offsets.last - height);

  static double fitWidth(Size viewport, int padding) =>
      math.min(viewport.width * (1 - padding.clamp(0, 25) / 50), 960.0);
  final double width;
  final int gap;
  final ChapterImageRequests requests;
  // Whole, rotated and split pages each use one sliver and ordinal.
  final bool? rightFirst;
  final int turn;
  bool get transformsWide => rightFirst != null || turn != 0;
  final List<double> offsets;
  late final double extent;

  int get count => offsets.length - 1;
  bool transforms(double? ratio) =>
      transformsWide && ratio != null && ratio > 0 && ratio < 1;

  double scaledHeight(double ratio, {bool estimate = false}) {
    // Rotation swaps axes. Splitting doubles each half's height, twice.
    final displayed = estimate || !transforms(ratio)
        ? ratio
        : rightFirst != null
        ? ratio * 4
        : 1 / ratio;
    return (width * displayed).clamp(1.0, 32768.0);
  }

  // Wait for the grid to accept a newly learned or cropped aspect before
  // changing the frame inside its slot.
  bool ready(int page, double? ratio) =>
      transforms(ratio) && (height(page) - scaledHeight(ratio!)).abs() < .5;
  // Only space between panels. Aspect, split seams and saved fractions
  // refer to the image itself, independent of the selected spacing.
  int _gapAfter(int page) => page + 1 < count ? gap : 0;
  double height(int page) =>
      offsets[page + 1] - offsets[page] - _gapAfter(page);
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

  int _firstArtwork(double pixels) {
    final page = _pageAt(pixels);
    if (gap == 0 || page + 1 == count) return page;
    return pixels >= offsets[page + 1] - gap ? page + 1 : page;
  }

  // Use one column of exact panel rectangles. The default varied-extent list
  // walks from page zero to find a child, even though we know every offset.
  @override
  SliverGridLayout getLayout(SliverConstraints constraints) => this;

  @override
  bool shouldRelayout(_Strip oldDelegate) =>
      rightFirst != oldDelegate.rightFirst ||
      turn != oldDelegate.turn ||
      !identical(offsets, oldDelegate.offsets);

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) =>
      _pageAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    // Mount the next two slots by ordinal. A pixel cache sized for two
    // tall panels could also mount hundreds of short panels behind them.
    final last = _pageAt(scrollOffset);
    return requests.lowMemory
        ? last
        : math.min(count - 1, last + _preloadAhead);
  }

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
    final first = _firstArtwork(pixels);
    final end = pixels + math.max(0.0, viewport - .001);
    return (
      first: first,
      last: end < offsets[first + 1] ? first : _pageAt(end),
    );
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
          : atEnd && extent > .5
          ? count - 1
          : _firstArtwork(pixels + .001),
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
    return math.min(
      extent,
      offsets[page] + math.max(0.0, logical - page) * height(page),
    );
  }

  double remapPoint(_Strip previous, double pixels) {
    final page = previous._pageAt(pixels);
    final part = (pixels - previous.offsets[page]) / previous.height(page);
    return offsets[page] + part.clamp(0.0, 1.0) * height(page);
  }

  // Map the viewport center through the original image, even if its two
  // halves exchange places. Only the panel under the center needs a lookup.
  Offset remapCenter(
    _Strip old,
    double pixels,
    double horizontal,
    double? Function(int) ratioOf,
  ) {
    final page = old._pageAt(pixels);
    final ratio = ratioOf(page);
    final wasReady = old.ready(page, ratio);
    final isReady = ready(page, ratio);
    final from = wasReady ? old.rightFirst : null;
    final to = isReady ? rightFirst : null;
    final delta = ((isReady ? turn : 0) - (wasReady ? old.turn : 0)) % 4;
    var x = (.5 + horizontal / old.width).clamp(0.0, 1.0);
    var y = ((pixels - old.offsets[page]) / old.height(page)).clamp(0.0, 1.0);
    if (from != to || delta != 0) {
      if (from != null) {
        final lower = y >= .5;
        x = (x + (from != lower ? 1 : 0)) / 2;
        y = y * 2 - (lower ? 1 : 0);
      }
      (x, y) = switch (delta) {
        1 => (1.0 - y, x),
        2 => (1.0 - x, 1.0 - y),
        3 => (y, 1.0 - x),
        _ => (x, y),
      };
      if (to != null) {
        // A center exactly on the seam belongs to the first reading half.
        final right = x == .5 ? to : x > .5;
        x = x * 2 - (right ? 1 : 0);
        y = (y + (right != to ? 1 : 0)) / 2;
      }
    }
    return Offset((x - .5) * width, offsets[page] + y * height(page));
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
    // A step animation still targets pixels from the old strip. Stop that
    // drive before restoring the page, even when the new anchor happens to
    // match the current pixel. Leave direct drags and flings to the physics.
    if (activity is DrivenScrollActivity) goIdle();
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
    this.onImageDisplay,
    this.trimBorders = false,
    this.onPageTool,
    this.followSource,
    this.bookLayout,
    this.onLayoutChanged,
    this.onSaveLayout,
    this.hasSavedLayout = false,
    this.savingLayout = false,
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
  final VoidCallback? onImageDisplay;
  final bool trimBorders;

  /// The zero-based image ordinal within this chapter, never a spread index.
  final Future<void> Function(int page)? onPageTool;
  final bool? followSource;
  final ImageBookLayout? bookLayout;
  final ValueChanged<ImageBookLayout>? onLayoutChanged;
  final ValueChanged<ImageBookLayout?>? onSaveLayout;
  final bool hasSavedLayout, savingLayout;

  @override
  State<ImageChapterViewer> createState() => ImageChapterViewerState();
}

class ImageChapterViewerState extends State<ImageChapterViewer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // The reader can recreate its viewer between chapters. Only this route's
  // page storage remembers the choice, independently of reading direction.
  static final _spreadChoice = Object();
  static final _coverChoice = Object();
  static final _wideChoice = Object();
  static final _fitChoice = Object();
  bool _twoPages = false;
  bool _cover = true;
  bool _widePages = false;
  bool _missingSizes = false;
  _WideSpreads? _layout;
  _PageFit _fit = _PageFit.contain;
  ImageBookLayout get _currentLayout => (
    mode: widget.mode,
    fit: _fit.name,
    paired: _twoPages,
    cover: _cover,
    wide: _widePages,
  );

  (bool, bool, bool) get _bookPairing {
    final layout = widget.bookLayout;
    return (
      layout?.paired ?? false,
      layout?.cover ?? true,
      layout?.wide ?? false,
    );
  }

  _PageFit get _bookFit => _PageFit.fromLayout(
    widget.bookLayout?.fit ?? widget.options.imagePageFit,
  );

  void _setPairing((bool, bool, bool) pairing) {
    if (_cover != pairing.$2) _layout = null;
    _twoPages = pairing.$1;
    _cover = pairing.$2;
    _widePages = pairing.$3;
  }

  bool _manualZoom = false;
  bool _fitPending = false;
  bool _enteredBackwards = false;
  // The chosen side belongs to the artwork. Its ordinal changes when the
  // reader reverses the order or changes between LTR and RTL.
  bool? _rightHalf;
  bool get _rightFirst => _rtl != widget.options.splitWideReversed;
  bool get _secondHalf =>
      _rightHalf == null ? _enteredBackwards : _rightHalf != _rightFirst;
  PointerDownEvent? _halfSwipe;
  bool get _split => _splitPage(_location.value.page, widget.size);
  bool get _halfStops => _split && !_fitPending;
  bool get _splitMode =>
      widget.options.splitWidePage &&
      widget.mode != 'webtoon' &&
      widget.size.width < widget.size.height;
  bool _pageToolBusy = false;
  int? _turnTarget;
  int _turnGeneration = 0;
  late ScrollController _scroll;
  _Strip? _strip;
  bool _stripRtl = false;
  bool? get _stripOrder => widget.options.splitWideStrip
      ? _stripRtl != widget.options.splitWideStripReversed
      : null;
  int get _stripTurn => widget.options.splitWideStrip
      ? 0
      : _portraitTurn(widget.size, widget.options.stripQuarterTurn);

  _Strip _measureStrip() => _Strip(
    widget.pictures,
    widget.size,
    _learned,
    widget.options.stripSidePadding,
    widget.options.stripPageGap.clamp(0, 32),
    _stripOrder,
    _stripTurn,
    trimmed: widget.trimBorders,
  );
  final _learned = <int, double>{};
  bool _needsLayout = false, _layoutQueued = false;
  bool _scrolledToEnd = false;
  final _visible = ValueNotifier<({int first, int last})>((first: 0, last: 0));
  ({int page, double fraction, bool? rightFirst})? _stripPlace;
  final _location = ValueNotifier<_Location>((page: 0, start: true, end: true));
  final _drag = ValueNotifier<double?>(null);
  final _zoom = TransformationController();
  late final AnimationController _zoomMotion;
  Matrix4Tween? _zoomPath;
  bool _tapMotion = false;
  final _pointers = <int>{};
  bool _controlsOnly = false;
  Offset? _doubleTap;
  bool get _doubleTapEnabled =>
      _strip == null || widget.options.stripDoubleTapZoom;
  // Share one immutable filter across panels, page turns and zoom changes.
  late ColorFilter? _filter = _imageFilter(_imageColors(widget.options));
  bool _zoomed = false;
  double? _panY;
  double? _travel;
  bool _beganAtStart = false, _beganAtEnd = false;
  final _jumpDialog = ImagePageJump();
  final _readingFocus = FocusNode();
  final _panRoom = ValueNotifier<({bool up, bool down, bool back, bool ahead})>(
    (up: false, down: false, back: false, ahead: false),
  );
  late double _fraction;

  int get _count => widget.pictures.images.items.length;
  int get _ahead => widget.pictures.requests.lowMemory ? 0 : _preloadAhead;
  bool get _rtl => widget.mode == 'rtl';
  bool _roomForPair(Size size) =>
      _count >= 2 && size.width >= Space.tablet && size.width > size.height;
  bool get _canPair => widget.mode != 'webtoon' && _roomForPair(widget.size);
  bool _pairedAt(Size size) =>
      _twoPages && (!_cover || _count > 2) && _roomForPair(size);
  bool get _paired => _strip == null && _pairedAt(widget.size);

  // Only PageView uses spread indices. Persist, seek and bookmark individual
  // logical pages, including the second page of an already visible spread.
  // Never regroup as a side effect of decoding an unknown-size page.
  bool _prepareSpreads() {
    if (_missingSizes) return false;
    _layout ??= _WideSpreads.build(widget.pictures, _cover);
    _missingSizes = _layout == null;
    return !_missingSizes;
  }

  _WideSpreads? get _wide => _widePages ? _layout : null;
  int get _shift => _cover ? 1 : 0;
  int _spread(int page, [bool? paired]) =>
      (paired ?? _paired) ? _wide?.spread(page) ?? (page + _shift) ~/ 2 : page;
  int _first(int spread, [bool? paired]) => (paired ?? _paired)
      ? _wide?.first(spread) ?? math.max(0, 2 * spread - _shift)
      : spread;
  int _last(int spread, [bool? paired]) => (paired ?? _paired)
      ? _wide?.last(spread) ?? math.min(2 * spread + 1 - _shift, _count - 1)
      : spread;

  bool get _locked => _zoomed || _pointers.length > 1 || _halfStops;
  // A width/height fit is a reading mode. Its edge taps should step through
  // the magnified page just like the arrows, while a manual zoom stays put.
  bool get _zoomCapturesTap =>
      _zoomed &&
      (_manualZoom ||
          _strip != null ||
          !_halfStops && _fit == _PageFit.contain);
  bool get _animate => widget.options.animate && activeMotion(context);

  bool _unknownSize(int page, {bool? trimmed}) {
    if (trimmed ?? widget.trimBorders) return true;
    final item = widget.pictures.images.items[page];
    return item.width <= 0 || item.height <= 0;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.onLayoutChanged != null) {
      _setPairing(_bookPairing);
      _fit = _bookFit;
    } else {
      final storage = PageStorage.maybeOf(context);
      _twoPages =
          storage?.readState(context, identifier: _spreadChoice) == true;
      _cover = storage?.readState(context, identifier: _coverChoice) != false;
      _widePages = storage?.readState(context, identifier: _wideChoice) == true;
      final fit = storage?.readState(context, identifier: _fitChoice);
      _fit = fit is _PageFit ? fit : _bookFit;
    }
    _zoom.addListener(_zoomChanged);
    _zoomMotion =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 170),
        )..addListener(() {
          final path = _zoomPath;
          if (path == null) return;
          _zoom.value = path.transform(
            Curves.easeOutCubic.transform(_zoomMotion.value),
          );
        });
    _zoomMotion.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _tapMotion = false;
        _zoomPath = null;
        _queueLayout();
      }
    });
    _configure(widget.initialFraction);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      // The enclosing reader already autofocuses. Only take over from an
      // ancestor so a focused toolbar or an open drawer keeps keyboard input.
      if (_readingFocus.ancestors.contains(
        FocusManager.instance.primaryFocus,
      )) {
        _readingFocus.requestFocus();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tapMotion && !activeMotion(context)) _cancelDoubleTap();
    // Webtoon mode has no horizontal page direction. Follow the same
    // direction as the strip's navigation controls, independent of paged RTL.
    _stripRtl = Directionality.of(context) == TextDirection.rtl;
    final strip = _strip;
    if (strip != null && strip.rightFirst != _stripOrder) {
      _reflow(before: widget.size);
    }
  }

  @override
  void didUpdateWidget(ImageChapterViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final colors = _imageColors(widget.options);
    if (colors != _imageColors(oldWidget.options)) {
      _filter = _imageFilter(colors);
    }
    final changed = oldWidget.pictures != widget.pictures;
    final trimChanged = oldWidget.trimBorders != widget.trimBorders;
    final switched =
        (oldWidget.mode == 'webtoon') != (widget.mode == 'webtoon');
    if (changed ||
        trimChanged ||
        oldWidget.mode != widget.mode ||
        oldWidget.size != widget.size ||
        !_doubleTapEnabled ||
        oldWidget.options.doubleTapZoomMs != widget.options.doubleTapZoomMs ||
        oldWidget.options.animate != widget.options.animate) {
      _cancelDoubleTap();
    }
    final orderChanged =
        oldWidget.options.splitWidePage != widget.options.splitWidePage ||
        widget.options.splitWidePage &&
            (oldWidget.options.splitWideReversed !=
                    widget.options.splitWideReversed ||
                oldWidget.mode != widget.mode);
    final reframeSplit =
        orderChanged &&
        widget.mode != 'webtoon' &&
        widget.size.width < widget.size.height;
    if (changed) _rightHalf = null;
    if (changed ||
        switched ||
        trimChanged ||
        orderChanged ||
        oldWidget.size != widget.size) {
      _halfSwipe = null;
    }
    final controlled = widget.onLayoutChanged != null;
    final pairing =
        controlled && _bookPairing != (_twoPages, _cover, _widePages)
        ? _bookPairing
        : null;
    final defaultChanged =
        oldWidget.options.imagePageFit != widget.options.imagePageFit;
    final fitChanged = (controlled || defaultChanged) && _fit != _bookFit;
    if (fitChanged) {
      _fit = _bookFit;
      _manualZoom = false;
    }
    if (defaultChanged && !controlled) {
      PageStorage.maybeOf(context)
          ?.writeState(context, _bookFit, identifier: _fitChoice);
    }
    final handoffPage = switched && !changed && _strip == null
        ? _focusedPanel(oldWidget.size, oldWidget.mode == 'rtl')
        : null;
    // On a live spread, capture the old panel's focal point before applying
    // new pairing rules. A strip or fresh controller has no spread to retain.
    if (pairing != null &&
        (changed || switched || trimChanged || _strip != null)) {
      _setPairing(pairing);
    }
    if (changed || switched || trimChanged) {
      _reconfigure(
        changed: changed,
        switched: switched,
        trimChanged: trimChanged,
        focusedPage: handoffPage,
      );
      return;
    }
    final before = oldWidget.size;
    final after = widget.size;
    final previousTurn = oldWidget.options.splitWidePage
        ? 0
        : oldWidget.options.imageQuarterTurn;
    final turnChanged =
        previousTurn != widget.options.imageQuarterTurn &&
        _pageTurn(_location.value.page, before, preference: previousTurn) !=
            _pageTurn(_location.value.page, after);
    final stripChanged =
        _strip != null &&
        (oldWidget.options.stripSidePadding !=
                widget.options.stripSidePadding ||
            oldWidget.options.stripPageGap != widget.options.stripPageGap ||
            _strip!.rightFirst != _stripOrder ||
            _strip!.turn != _stripTurn);
    if (before == after &&
        oldWidget.mode == widget.mode &&
        !stripChanged &&
        !turnChanged &&
        !reframeSplit &&
        (_strip != null || pairing == null && !fitChanged)) {
      return;
    }
    _zoomMotion.stop();
    if (_strip != null) {
      _reflow(before: before);
      return;
    }
    if (reframeSplit && (_split || oldWidget.options.splitWidePage)) {
      _manualZoom = false;
    }
    _reframe(
      before,
      oldWidget.mode == 'rtl',
      pairing: pairing,
      previousTurn: previousTurn,
    );
  }

  void _setSpread(bool paired, bool cover, {bool? widePages}) {
    final wide = widePages ?? _widePages;
    if (!_canPair ||
        (_twoPages == paired && _cover == cover && _widePages == wide)) {
      return;
    }
    setState(() => _reframe(widget.size, _rtl, pairing: (paired, cover, wide)));
    if (widget.onLayoutChanged case final update?) {
      update(_currentLayout);
      return;
    }
    final storage = PageStorage.maybeOf(context);
    storage?.writeState(context, _twoPages, identifier: _spreadChoice);
    storage?.writeState(context, _cover, identifier: _coverChoice);
    storage?.writeState(context, _widePages, identifier: _wideChoice);
  }

  // Keep the selected page whenever any of it is visible. A pan completely
  // across the gutter is the exception when the spread is about to disappear.
  int _focusedPanel(Size before, bool wasRtl) {
    final page = _location.value.page;
    if (!_zoomed || !_pairedAt(before) || before.isEmpty) return page;
    final spread = _spread(page, true);
    final visible = _exposedPair(
      _first(spread, true),
      _last(spread, true),
      viewport: before,
      rtl: wasRtl,
    );
    return visible == null ? page : page.clamp(visible.first, visible.last);
  }

  // Map the visible point through the selected panel's actual drawing, not
  // through the padding around it. Pairing never changes a bookmark's page.
  void _reframe(
    Size before,
    bool wasRtl, {
    (bool, bool, bool)? pairing,
    int? previousTurn,
  }) {
    _zoomMotion.stop();
    final paired = _pairedAt(before);
    final page = paired && (!_paired || pairing != null)
        ? _focusedPanel(before, wasRtl)
        : _location.value.page;
    final oldSpread = _spread(page, paired);
    final oldFirst = _first(oldSpread, paired);
    final oldLast = _last(oldSpread, paired);
    var anchor = page;
    final oldTurn = oldFirst == oldLast
        ? _pageTurn(page, before, preference: previousTurn)
        : 0;
    var oldArt = _panelArt(
      page,
      before,
      oldFirst,
      oldLast,
      wasRtl,
      turn: oldTurn,
    );
    final scale = _zoom.value.getMaxScaleOnAxis();
    final manual = _manualZoom;
    Offset? focal;
    if (_zoomed && !oldArt.isEmpty) {
      final center = _zoom.toScene(before.center(Offset.zero));
      if (pairing == null &&
          paired &&
          _paired &&
          oldFirst != oldLast &&
          !oldArt.contains(center)) {
        // A pan can cross the gutter without changing the saved page.
        final neighbor = page == oldFirst ? oldLast : oldFirst;
        final other = _panelArt(neighbor, before, oldFirst, oldLast, wasRtl);
        if (other.contains(center)) {
          anchor = neighbor;
          oldArt = other;
        }
      }
      focal = Offset(
        ((center.dx - oldArt.left) / oldArt.width).clamp(0.0, 1.0),
        ((center.dy - oldArt.top) / oldArt.height).clamp(0.0, 1.0),
      );
    }
    if (pairing != null) _setPairing(pairing);
    if (paired != _paired || pairing != null) {
      _reconfigure(focusedPage: page);
    } else {
      _pagedWindow();
    }
    _manualZoom = manual;
    if (focal == null ||
        widget.size.isEmpty ||
        _split && (!manual || before.width >= before.height)) {
      _applyFit();
      return;
    }
    final spread = _spread(page);
    final first = _first(spread), last = _last(spread);
    final turn = first == last ? _pageTurn(anchor, widget.size) : 0;
    final art = _panelArt(anchor, widget.size, first, last, _rtl, turn: turn);
    // Keep the same point in the source artwork under the viewport center,
    // including a direct clockwise-to-counterclockwise change.
    final mapped = switch ((turn - oldTurn) % 4) {
      1 => Offset(1 - focal.dy, focal.dx),
      2 => Offset(1 - focal.dx, 1 - focal.dy),
      3 => Offset(focal.dy, 1 - focal.dx),
      _ => focal,
    };
    final point = Offset(
      art.left + mapped.dx * art.width,
      art.top + mapped.dy * art.height,
    );
    final bounds = _artBounds(page);
    if (bounds.isEmpty) return;
    _zoom.value = _fitTransform(
      _fit,
      focal: Offset(
        (point.dx - bounds.left) / bounds.width,
        (point.dy - bounds.top) / bounds.height,
      ),
      manualScale: manual ? scale : null,
    );
  }

  void _reconfigure({
    bool changed = false,
    bool switched = false,
    bool trimChanged = false,
    int? focusedPage,
  }) {
    final handoff = switched && !changed;
    final scale =
        handoff &&
            !trimChanged &&
            widget.onLayoutChanged != null &&
            _manualZoom &&
            _zoomed &&
            !widget.size.isEmpty
        ? _zoom.value.getMaxScaleOnAxis().clamp(1.0, 4.0)
        : null;
    final previousPage = _location.value.page;
    var page = focusedPage ?? previousPage;
    if (page != previousPage) {
      _rightHalf = null;
      _stripPlace = null;
    }
    if (!changed && _zoomed && _strip != null) {
      // Panning a zoomed strip can hide the scroll controller's anchor.
      final visible = _visible.value;
      page = page.clamp(visible.first, visible.last);
      if (page != _location.value.page) _rightHalf = null;
      if (trimChanged && !switched && page != _location.value.page) {
        _fraction = page / _count;
      }
    }
    final previous = _strip;
    if (handoff && previous != null) {
      final controller = _scroll as _StripScroll;
      final offset =
          controller.anchor ??
          (controller.hasClients
              ? controller.offset
              : controller.initialScrollOffset);
      final top = offset + _zoom.toScene(Offset.zero).dy;
      final first = _stripFirst(
        previous,
        page,
        trimmed: trimChanged ? !widget.trimBorders : widget.trimBorders,
      );
      final seam = previous.offsets[page] + previous.height(page) / 2;
      if (first != null && (_rightHalf == null || _zoomed)) {
        _rightHalf = first != (top >= seam);
      }
      final pannedHalf = first != null && (top >= seam) != (offset >= seam);
      _stripPlace = page == _location.value.page && !pannedHalf
          ? (page: page, fraction: _fraction, rightFirst: first)
          : null;
    }
    _turnTarget = null;
    _fitPending = false;
    final old = _scroll;
    old.removeListener(_scrolled);
    old.removeListener(_pagedWindow);
    // Drop ratios with the old controller so late frames cannot seed the
    // next variant. Spread grouping stays tied to the stored logical pages.
    if (changed || trimChanged) {
      _learned.clear();
    }
    if (changed) {
      _dismissJump();
      _layout = null;
      _missingSizes = false;
      _stripPlace = null;
    }
    _needsLayout = false;
    _drag.value = null;
    _panY = null;
    _travel = null;
    _pointers.clear();
    // Paged fit resets the transform after attaching the new spread map.
    // Notifying the old controller here could request an unrelated page.
    if (widget.mode == 'webtoon' && scale == null) _resetZoom();
    _configure(
      changed ? widget.initialFraction : _fraction,
      page: !changed && (handoff || widget.mode != 'webtoon') ? page : null,
    );
    if (scale != null && !_split && !(_splitMode && _pageRatio(page) == null)) {
      _restoreModeZoom(page, scale);
    }
    final active = _scroll;
    // A replacement PageController starts on the exposed panel. It won't
    // send a page change for that initial page when a spread collapses.
    final refocused = !changed && _location.value.page != previousPage;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
      if ((switched || refocused) && mounted && active == _scroll) {
        widget.onProgress(_fraction);
      }
    });
  }

  void _restoreModeZoom(int page, double scale) {
    _zoomMotion.stop();
    _manualZoom = true;
    final size = widget.size;
    final strip = _strip;
    if (strip != null) {
      // The final panels may share one clamped scroll position. Bring the
      // requested panel into the zoomed viewport without moving the list.
      final offset = _scroll.initialScrollOffset;
      final first = _stripFirst(strip, page);
      final lower = first != null && _rightHalf != null && _rightHalf != first;
      final top =
          (strip.offsets[page] + (lower ? strip.height(page) / 2 : 0) - offset)
              .clamp(0.0, size.height - size.height / scale);
      _zoom.value = Matrix4.diagonal3Values(scale, scale, 1)
        ..setTranslationRaw((1 - scale) * size.width / 2, -top * scale, 0);
      _stripWindow(strip, offset);
      return;
    }
    final spread = _spread(page);
    final panel = _panelArt(page, size, _first(spread), _last(spread), _rtl);
    final bounds = _artBounds(page);
    if (panel.isEmpty || bounds.isEmpty) return;
    final y = panel.top + math.min(panel.height, size.height / scale) / 2;
    _zoom.value = _fitTransform(
      _fit,
      manualScale: scale,
      focal: Offset(
        (panel.center.dx - bounds.left) / bounds.width,
        (y - bounds.top) / bounds.height,
      ),
    );
  }

  // A clockwise quarter turn puts the left side at the top. Only use
  // accepted image dimensions, never the estimate for an undecoded crop.
  bool? _stripFirst(_Strip strip, int page, {bool? trimmed}) {
    if (!strip.transformsWide) return null;
    final ratio = _pageRatio(page, trimmed: trimmed);
    if (!strip.ready(page, ratio)) return null;
    return strip.rightFirst ?? strip.turn < 0;
  }

  double? _halfProgress(_Strip strip, int page) {
    final right = _rightHalf;
    if (right == null) return null;
    final first = _stripFirst(strip, page);
    if (first == null) return null;
    final place = _stripPlace;
    if (place != null && place.page == page && place.rightFirst == first) {
      return place.fraction;
    }
    final part = first == right ? 0.0 : .5;
    if (_count > 1) return (page + part) / _count;
    return strip.extent > 0
        ? (part * strip.height(page) / strip.extent).clamp(0.0, 1.0)
        : 0.0;
  }

  void _configure(double saved, {int? page}) {
    _fraction = saved.clamp(0.0, 1.0);
    _scrolledToEnd = false;
    _controlsOnly = true;
    _enteredBackwards = false;
    if (widget.mode == 'webtoon') {
      final strip = _measureStrip();
      _strip = strip;
      if (page != null) {
        final savedPlace = _stripPlace;
        final prior =
            savedPlace != null &&
                savedPlace.page == page &&
                savedPlace.rightFirst == _stripFirst(strip, page)
            ? savedPlace.fraction
            : page / _count;
        _fraction = _halfProgress(strip, page) ?? prior;
      }
      final offset = strip.resume(_fraction);
      _location.value = strip.location(offset, target: _fraction);
      _visible.value = strip.visible(offset, widget.size.height);
      _scroll = _StripScroll(offset)..addListener(_scrolled);
    } else {
      _strip = null;
      if (_paired && _widePages) _prepareSpreads();
      final initial = page ?? (_fraction * (_count - 1)).round();
      _location.value = _pagedLocation(initial);
      if (page != null && _count > 1) _fraction = page / (_count - 1);
      final spread = _spread(initial);
      _visible.value = (first: _first(spread), last: _last(spread));
      _scroll = PageController(initialPage: spread, keepPage: false)
        ..addListener(_pagedWindow);
      _applyFit();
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
    if (strip == null) {
      final active = _scroll;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            active != _scroll ||
            _fitPending ||
            _spread(page) != _spread(_location.value.page)) {
          return;
        }
        if (_pointers.isNotEmpty) {
          if (!_manualZoom && _split) {
            _fitPending = true;
            _controlsOnly = true;
            _halfSwipe = null;
          }
          return;
        }
        if (_manualZoom) {
          _zoomChanged();
        } else {
          _applyFit();
        }
      });
      return;
    }
    if (!strip.transforms(ratio) &&
        (strip.scaledHeight(ratio) - strip.height(page)).abs() < .5) {
      return;
    }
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
          _zoomMotion.isAnimating ||
          _drag.value != null ||
          !_scroll.hasClients ||
          _scroll.position.isScrollingNotifier.value) {
        return;
      }
      setState(() => _reflow(before: _zoomed ? widget.size : null));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _reflow({Size? before}) {
    _travel = null;
    final old = _strip!;
    final padding = widget.options.stripSidePadding;
    final next =
        !_needsLayout &&
            old.gap == widget.options.stripPageGap.clamp(0, 32) &&
            (old.rightFirst == null) == (_stripOrder == null) &&
            old.turn.abs() == _stripTurn.abs() &&
            _Strip.fitWidth(widget.size, padding) == old.width
        ? _Strip.resize(old, widget.size.height, _stripOrder, _stripTurn)
        : _measureStrip();
    // At the estimated end of an unmeasured strip, the first visible line
    // can still belong to an earlier panel. Do not skip newly revealed
    // content when the last image grows. Explicit End and resume remain exact.
    if (_needsLayout && _scrolledToEnd && _fraction == 1) {
      final top = math.min(next.extent, next.remapPoint(old, old.extent));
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
    final learning = _needsLayout;
    _needsLayout = false;
    var offset = next.resume(_fraction);
    final controller = _scroll as _StripScroll;
    final previous =
        controller.anchor ??
        (controller.hasClients
            ? controller.offset
            : controller.initialScrollOffset);
    final transformed = old.transformsWide || next.transformsWide;
    Offset? mapped;
    if (before != null &&
        !before.isEmpty &&
        !widget.size.isEmpty &&
        old.width > 0 &&
        (_zoomed || transformed)) {
      final center = _zoom.toScene(before.center(Offset.zero));
      mapped = next.remapCenter(
        old,
        previous + center.dy,
        center.dx - before.width / 2,
        _pageRatio,
      );
      // Keep direct page jumps and the two ends exact. A resize between
      // jumps is a viewport change, never a new saved progress event.
      final logical = _fraction * _count;
      final jump = (logical - logical.round()).abs() < 1e-9;
      // A zoomed pan can now move into previously unmeasured strip pages.
      // Keep the artwork under the focal point as those heights arrive.
      if (controller.hasClients &&
          (!jump || _zoomed) &&
          (!learning || _zoomed)) {
        final proposed =
            (mapped.dy - center.dy * widget.size.height / before.height).clamp(
              0.0,
              next.extent,
            );
        final page = _location.value.page;
        // A short panel may share its screen with several later pages.
        // Keep the selected page in view if a neighbor now grows past it.
        if (_zoomed ||
            (proposed < next.offsets[page + 1] &&
                proposed + widget.size.height > next.offsets[page])) {
          offset = proposed;
        }
      }
    } else if (learning &&
        transformed &&
        _fraction > 0 &&
        _fraction < 1 &&
        (old.resume(_fraction) - previous).abs() > .5) {
      // Another panel decoded after a resize. Retain the adjusted viewport
      // without manufacturing a progress write for the resize.
      offset = math.min(next.extent, next.remapPoint(old, previous));
    }
    // A late crop can make a panel splittable for the first time. Keep
    // the mode handoff pinned only until the reader scrolls or seeks.
    if (!_zoomed && _rightHalf != null) {
      final progress = _halfProgress(next, _location.value.page);
      if (progress != null) {
        _fraction = progress;
        offset = next.resume(progress);
      }
    }
    controller.anchor = offset;
    _location.value = next.location(offset, target: _fraction);
    _strip = next;
    if (_zoomed && mapped != null) {
      // The list keeps its logical resume point. Preserve the pixel under
      // the zoomed viewport center relative to the actual panel as well.
      final scale = _zoom.value.getMaxScaleOnAxis();
      final x = widget.size.width / 2 + mapped.dx;
      final y = mapped.dy - offset;
      final limits = _panLimits(scale);
      _zoom.value = Matrix4.copy(_zoom.value)
        ..setTranslationRaw(
          (widget.size.width / 2 - x * scale).clamp(limits.minX, limits.maxX),
          (widget.size.height / 2 - y * scale).clamp(limits.minY, limits.maxY),
          0,
        );
    }
    _stripWindow(next, offset);
  }

  _Location _pagedLocation(int page) => (
    page: page,
    start: _spread(page) == 0,
    end: _spread(page) == _spread(_count - 1),
  );

  @override
  void didHaveMemoryPressure() {
    setState(widget.pictures.requests.trimMemory);
    if (_paired && _zoomed) _pagedWindow(trim: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
    _rightHalf = null;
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
    final top =
        offset + (-matrix.storage[13] / scale).clamp(0.0, height - visible);
    final last = _visible.value;
    if (last.first == last.last &&
        last.first < strip.count &&
        strip.offsets[last.first] <= top &&
        (strip.gap == 0 || top < strip.offsets[last.first + 1] - strip.gap) &&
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

  void _spreadWindow(int spread, {bool trim = false}) {
    final first = _first(spread);
    final last = _last(spread);
    final matrix = _zoom.value;
    final scale = matrix.getMaxScaleOnAxis();
    if (first != last && scale > 1.001 && widget.pictures.requests.lowMemory) {
      final size = widget.size;
      final view = Rect.fromLTWH(
        -matrix.storage[12] / scale,
        -matrix.storage[13] / scale,
        size.width / scale,
        size.height / scale,
      );
      // Reopen as soon as art enters view. Keep a small exit margin during
      // pans so jitter at the gutter doesn't repeatedly release the decoder.
      final previous = _visible.value;
      bool visible(int page) {
        final retained =
            !trim && previous.first <= page && page <= previous.last;
        final art = _panelArt(page, size, first, last, _rtl);
        return art.overlaps(retained ? view.inflate(Space.xs / scale) : view);
      }

      final a = visible(first);
      final b = visible(last);
      // Above or below the shorter panel the viewport can miss both
      // artworks. An empty range releases both without changing the anchor.
      _visible.value = (first: a ? first : last, last: b ? last : first);
      return;
    }
    _visible.value = (first: first, last: last);
  }

  void _pagedWindow({bool trim = false}) {
    final controller = _scroll;
    if (controller is! PageController || widget.size.isEmpty) return;
    if (!controller.hasClients || !controller.position.hasContentDimensions) {
      _spreadWindow(_spread(_location.value.page), trim: trim);
      return;
    }
    final page = controller.page;
    if (page == null) return;
    // Logical reading order is the same in both directions. Only the
    // departing and entering spreads can intersect a horizontal viewport.
    final width = widget.size.width;
    final position = page.clamp(0.0, _spread(_count - 1).toDouble());
    final nearest = position.round();
    if ((position - nearest).abs() * width < .5) {
      _spreadWindow(nearest, trim: trim);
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
    if (_spread(_location.value.page) == spread) return;
    // PageView announces a page halfway through a swipe. Applying its crop
    // here would magnify both pages and disable scrolling before it settles.
    final defer =
        _turnTarget == null &&
        !_zoomed &&
        (_fit != _PageFit.contain || _splitMode) &&
        _scroll.hasClients &&
        _scroll.position.isScrollingNotifier.value;
    _selectPage(_first(spread), defer: defer);
  }

  void _recordPage(int page) {
    if (_location.value.page != page) {
      _rightHalf = null;
      _cancelDoubleTap();
    }
    if (_stripPlace?.page != page) _stripPlace = null;
    _location.value = _pagedLocation(page);
    if (_count > 1) _record(page / (_count - 1));
  }

  void _focusPanel(int page) {
    if (!_paired ||
        _pointers.isNotEmpty ||
        _drag.value != null ||
        !_scroll.hasClients ||
        _scroll.position.isScrollingNotifier.value ||
        _spread(page) != _spread(_location.value.page)) {
      return;
    }
    final target = _panelFocus(page);
    if (target == null) return;
    _fitPending = false;
    _manualZoom = true;
    _recordPage(page);
    _moveZoom(target);
  }

  void _selectPage(int page, {bool defer = false, bool jump = false}) {
    // A manual crop belongs to the old artwork. Remember the entry edge
    // instead, including when dimensions arrive after the turn settles.
    _enteredBackwards = !jump && page < _location.value.page;
    _rightHalf = null;
    if (jump) _stripPlace = null;
    _halfSwipe = null;
    _manualZoom = false;
    _recordPage(page);
    _fitPending = defer;
    if (!defer) _applyFit();
  }

  void _applyFit() {
    if (_strip != null) return;
    _fitPending = false;
    _zoomMotion.stop();
    _manualZoom = false;
    final page = _location.value.page;
    if (_split) {
      _rightHalf ??= _rightFirst != _enteredBackwards;
      _zoom.value = _halfTransform(_secondHalf);
      return;
    }
    _zoom.value = _fitTransform(
      _fit,
      end:
          _enteredBackwards ||
          (_fit == _PageFit.height && page != _first(_spread(page))),
    );
  }

  void _setFit(_PageFit fit, {bool doubleTap = false}) {
    if (_strip != null || _pointers.length > (doubleTap ? 1 : 0)) return;
    final controller = _scroll as PageController;
    if (controller.hasClients &&
        controller.position.isScrollingNotifier.value) {
      _turnTarget = null;
      controller.jumpToPage(_spread(_location.value.page));
    }
    setState(() {
      _fit = fit;
      _enteredBackwards = false;
      if (doubleTap) {
        _manualZoom = false;
        _fitPending = false;
        _moveZoom(_fitTransform(fit), doubleTap: true);
      } else if (_split) {
        // An explicit fit command can inspect the whole page between
        // stops, without changing their order or the wide-page preference.
        _zoomMotion.stop();
        _manualZoom = true;
        _zoom.value = _fitTransform(fit);
      } else {
        _applyFit();
      }
    });
    if (widget.onLayoutChanged case final update?) {
      update(_currentLayout);
    } else {
      PageStorage.maybeOf(context)
          ?.writeState(context, fit, identifier: _fitChoice);
    }
  }

  void _resetView() {
    if (_split) {
      // Temporarily show the complete artwork without changing the saved
      // page fit or committing another reading stop.
      _resetZoom();
    } else if (_strip == null) {
      _setFit(_PageFit.contain);
    } else {
      _resetZoom();
    }
  }

  void _resetZoom() {
    _zoomMotion.stop();
    _manualZoom = false;
    if (_zoomed || !_zoom.value.isIdentity()) _zoom.value = Matrix4.identity();
  }

  void _zoomChanged() {
    final scroll = _scroll;
    final strip = _strip;
    final scale = _zoom.value.getMaxScaleOnAxis();
    final active = scale > 1.001;
    final limits = _panLimits(scale);
    final x = _zoom.value.storage[12];
    final y = _zoom.value.storage[13];
    if (active) {
      final left = x.clamp(limits.minX, limits.maxX);
      final top = y.clamp(limits.minY, limits.maxY);
      if ((left - x).abs() > .001 || (top - y).abs() > .001) {
        _zoom.value = Matrix4.copy(_zoom.value)
          ..setTranslationRaw(left, top, 0);
        return;
      }
    }
    // The corrected transform above notifies us synchronously. Publishing
    // the rejected pan first can cancel reads for panels that never left.
    if (strip != null && scroll is _StripScroll && scroll.hasClients) {
      _stripWindow(
        strip,
        scroll.anchor ?? scroll.offset.clamp(0.0, strip.extent),
      );
    }
    if (_paired && widget.pictures.requests.lowMemory) _pagedWindow();
    _panRoom.value = (
      up: active && limits.maxY - y > .5,
      down: active && y - limits.minY > .5,
      back:
          active &&
          strip == null &&
          (_rtl ? x - limits.minX : limits.maxX - x) > .5,
      ahead:
          active &&
          strip == null &&
          (_rtl ? limits.maxX - x : x - limits.minX) > .5,
    );
    if (active == _zoomed) return;
    setState(() => _zoomed = active);
    if (!active) _queueLayout();
  }

  void _updateInteraction(ScaleUpdateDetails details) {
    final strip = _strip;
    if (strip == null) {
      if (details.scale != 1) _manualZoom = true;
      return;
    }
    // The transform covers a single viewport. Pass only the unconsumed
    // movement at its edge to the strip, in unscaled scroll coordinates.
    final previous = _panY;
    final y = _zoom.value.storage[13];
    _panY = y;
    if (previous == null ||
        !_zoomed ||
        details.scale != 1 ||
        details.pointerCount != 1 ||
        _pointers.length != 1 ||
        _drag.value != null ||
        !_scroll.hasClients) {
      return;
    }
    final delta = details.focalPointDelta.dy;
    final room = _panRoom.value;
    if (delta == 0 || (delta < 0 ? room.down : room.up)) return;
    final remaining = delta - (y - previous);
    if (remaining * delta <= 0) return;
    final scale = _zoom.value.getMaxScaleOnAxis();
    final next = (_scroll.offset - remaining / scale).clamp(0.0, strip.extent);
    if (next != _scroll.offset) _scroll.jumpTo(next);
  }

  void _cancelDoubleTap() {
    _doubleTap = null;
    if (!_tapMotion) return;
    // Keep the current transform. An interrupted tween must never resume
    // against a different page, gesture or viewport.
    _zoomMotion.stop();
    _tapMotion = false;
    _zoomPath = null;
    _queueLayout();
  }

  void _finishDoubleTap() {
    final point = _doubleTap;
    _doubleTap = null;
    if (point == null ||
        !_doubleTapEnabled ||
        _jumpDialog.active ||
        _fitPending ||
        _turnTarget != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _toggleZoom(point);
  }

  void _toggleZoom([Offset? point]) {
    final size = widget.size;
    if (size.isEmpty || _pointers.length > 1) return;
    final doubleTap = point != null;
    if (_split && !_zoomed) {
      if (doubleTap) {
        _manualZoom = false;
        _moveZoom(_halfTransform(_secondHalf), doubleTap: true);
      } else {
        _applyFit();
      }
      return;
    }
    if (_zoomed) {
      if (_strip != null || doubleTap && _split) {
        _manualZoom = false;
        _moveZoom(Matrix4.identity(), doubleTap: doubleTap);
      } else if (doubleTap) {
        _setFit(_PageFit.contain, doubleTap: true);
      } else {
        _resetView();
      }
      return;
    }
    _manualZoom = true;
    final center = point ?? size.center(Offset.zero);
    _moveZoom(
      Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-center.dx, -center.dy, 0),
      doubleTap: doubleTap,
    );
  }

  void _adjustZoom(double factor) {
    if (_pointers.isNotEmpty || widget.size.isEmpty) return;
    final matrix = _zoom.value;
    final scale = matrix.getMaxScaleOnAxis();
    final next = (scale * factor).clamp(1.0, 4.0);
    if (_strip == null && next <= 1.001) {
      _resetView();
      return;
    }
    _manualZoom = true;
    double offset(double length, double current) =>
        (length / 2 + (current - length / 2) * next / scale).clamp(
          (1 - next) * length,
          0.0,
        );
    _moveZoom(
      Matrix4.diagonal3Values(next, next, 1)..setTranslationRaw(
        offset(widget.size.width, matrix.storage[12]),
        offset(widget.size.height, matrix.storage[13]),
        0,
      ),
    );
  }

  void _moveZoom(Matrix4 target, {bool doubleTap = false}) {
    _zoomMotion.stop();
    _tapMotion = false;
    final ms = widget.options.doubleTapZoomMs.clamp(0, 500);
    if (!_animate || doubleTap && ms == 0) {
      _zoomPath = null;
      _zoom.value = target;
      return;
    }
    _zoomPath = Matrix4Tween(begin: Matrix4.copy(_zoom.value), end: target);
    if (doubleTap) {
      // Use a one-shot duration. Toolbar zoom, keyboard zoom and panning
      // keep the controller's original timing.
      _tapMotion = true;
      _zoomMotion.value = 0;
      _zoomMotion.animateTo(1, duration: Duration(milliseconds: ms));
    } else {
      _zoomMotion.forward(from: 0);
    }
  }

  void _pointer(int id, bool down) {
    final locked = _locked;
    if (down) {
      // Tap recognition may finish after a zoom-out or a pinch has already
      // unlocked the list. That contact must not also turn a page.
      _controlsOnly =
          _pointers.isNotEmpty ||
          _zoomMotion.isAnimating ||
          _fitPending ||
          _turnTarget != null ||
          _zoomCapturesTap;
      if (_controlsOnly) _halfSwipe = null;
      _zoomMotion.stop();
      _tapMotion = false;
      _pointers.add(id);
      if (_pointers.length > 1) {
        _doubleTap = null;
        _manualZoom = true;
      }
    } else {
      _pointers.remove(id);
      if (_pointers.isEmpty) {
        if (_fitPending &&
            _strip == null &&
            _scroll.hasClients &&
            !_scroll.position.isScrollingNotifier.value) {
          _applyFit();
        }
        _queueLayout();
      }
    }
    if (_locked != locked || _halfStops && down && _pointers.length == 2) {
      _travel = null;
      setState(() {});
    }
  }

  // The PageView is locked while magnified. A single horizontal swipe at
  // the fitted half still follows the same stops as the navigation buttons.
  void _release(PointerUpEvent event) {
    final down = _halfSwipe;
    _halfSwipe = null;
    _pointer(event.pointer, false);
    if (down == null ||
        down.pointer != event.pointer ||
        !_halfStops ||
        _manualZoom && _zoomed ||
        _pointers.isNotEmpty ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final delta = event.position - down.position;
    if (delta.dx.abs() >= 48 && delta.dx.abs() > delta.dy.abs() * 2) {
      step((delta.dx < 0) != _rtl);
    }
  }

  void _tap(TapUpDetails details) {
    if (_jumpDialog.active || ModalRoute.isCurrentOf(context) != true) return;
    _readingFocus.requestFocus();
    final size = widget.size;
    if (_controlsOnly || _zoomCapturesTap || size.isEmpty) {
      widget.onAction(ReadingAction.controls);
      return;
    }
    final strip = _strip != null;
    widget.onAction(
      widget.options.imageTap(
        x: (details.localPosition.dx / size.width).clamp(0.0, 1.0),
        y: (details.localPosition.dy / size.height).clamp(0.0, 1.0),
        strip: strip,
        rtl: strip ? _stripRtl : _rtl,
      ),
    );
  }

  /// Restore a semantic page location, including the offset inside a tall
  /// page. The slider intentionally seeks to page boundaries instead.
  void restore(double fraction) {
    if (!_scroll.hasClients) return;
    final strip = _strip;
    if (strip == null) {
      seek(fraction);
    } else {
      _jumpInStrip(strip, fraction.clamp(0.0, 1.0));
    }
  }

  void _beginSeek() {
    _panY = null;
    _rightHalf = null;
    _stripPlace = null;
    _controlsOnly = true;
    _halfSwipe = null;
    _travel = null;
    _cancelDoubleTap();
  }

  void _jumpInStrip(_Strip strip, double fraction, {int? pageStart}) {
    _beginSeek();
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
    // Reset only after moving the list. The transform listener can now
    // publish the destination window without exposing old hidden panels.
    _resetZoom();
    _visible.value = strip.visible(offset, widget.size.height);
    _record(fraction);
  }

  void seek(double value, {bool startOfPage = false}) {
    if (!_scroll.hasClients) return;
    _turnTarget = null;
    final page = (value * (_count - 1)).round().clamp(0, _count - 1);
    final strip = _strip;
    if (strip == null) {
      _beginSeek();
      // Even a seek to the current spread is an explicit page destination.
      // PageView won't emit onPageChanged for that case.
      _selectPage(page, jump: true);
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
    if (_count < 2 ||
        !_scroll.hasClients ||
        _drag.value != null ||
        _jumpDialog.active ||
        host == null ||
        !host.isCurrent) {
      return;
    }
    final pictures = widget.pictures;
    final count = _count;
    final number = (_zoomed ? visiblePage() : _location.value.page) + 1;
    final result = await _jumpDialog.show(
      context,
      current: number,
      total: count,
    );
    if (!mounted || pictures != widget.pictures) return;
    if (result == null || count != _count || !host.isCurrent) return;
    // Both the slider and dialog target logical pages. In particular, page
    // N is the top of the last panel, not the bottom of a long strip.
    seek((result - 1) / (count - 1), startOfPage: true);
    _queueLayout();
  }

  void step(bool forward) {
    if (!_scroll.hasClients ||
        _pointers.length > 1 ||
        _jumpDialog.active ||
        _drag.value != null ||
        _pointers.isNotEmpty && _controlsOnly) {
      return;
    }
    final strip = _strip;
    if (_split) {
      if (_fitPending) return;
      if (forward != _secondHalf) {
        setState(() {
          _rightHalf = _rightFirst != forward;
          _stripPlace = null;
        });
        _applyFit();
        return;
      }
    }
    final room = _panRoom.value;
    final vertical = forward ? room.down : room.up;
    if (!_split && (vertical || (forward ? room.ahead : room.back))) {
      // Read the magnified viewport before leaving this page. In a strip
      // the underlying list takes over once the transformed edge is reached.
      final matrix = _zoom.value;
      final limits = _panLimits(matrix.getMaxScaleOnAxis());
      final dx = vertical
          ? 0.0
          : (forward != _rtl ? -.85 : .85) * widget.size.width;
      final dy = vertical ? (forward ? -.85 : .85) * widget.size.height : 0.0;
      _moveZoom(
        Matrix4.copy(matrix)..setTranslationRaw(
          (matrix.storage[12] + dx).clamp(limits.minX, limits.maxX),
          (matrix.storage[13] + dy).clamp(limits.minY, limits.maxY),
          0,
        ),
      );
      return;
    }
    final current = _location.value;
    // Before the first animation frame the old page can still be at a
    // chapter edge. Resolve a reverse turn against the requested spread.
    if (_turnTarget == null && (forward ? current.end : current.start)) {
      if (strip != null && _needsLayout) {
        // The estimated final panel can grow when the crop or split lands.
        // Let it settle before accepting a new chapter gesture.
        _resetZoom();
        _queueLayout();
        return;
      }
      if (!_split) _resetZoom();
      if (forward && _paired) _record(1);
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
      return;
    }
    const duration = Duration(milliseconds: 220);
    if (strip != null) {
      _zoomMotion.stop();
      final visible =
          _scroll.position.viewportDimension / _zoom.value.getMaxScaleOnAxis();
      final delta = visible * (forward ? .85 : -.85);
      final next = (_scroll.offset + delta).clamp(0.0, strip.extent);
      if (_animate) {
        unawaited(
          _scroll.animateTo(
            next,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
      } else {
        _scroll.jumpTo(next);
      }
    } else {
      final controller = _scroll as PageController;
      final pending = _turnTarget;
      final next = (pending ?? _spread(current.page)) + (forward ? 1 : -1);
      if (next < 0 || next > _spread(_count - 1)) return;
      _turnTarget = next;
      if (_animate &&
          pending == null &&
          !_zoomed &&
          !_splitMode &&
          _fit == _PageFit.contain) {
        final generation = ++_turnGeneration;
        unawaited(
          controller
              .animateToPage(
                next,
                duration: duration,
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() {
                if (mounted &&
                    controller == _scroll &&
                    generation == _turnGeneration) {
                  _turnTarget = null;
                }
              }),
        );
      } else {
        controller.jumpToPage(next);
        _turnTarget = null;
      }
    }
  }

  bool _onScroll(ScrollNotification event) {
    if (event.depth == 0 && event is ScrollEndNotification) {
      _queueLayout();
      if (_fitPending) {
        final active = _scroll;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              active == _scroll &&
              _fitPending &&
              active.hasClients &&
              !active.position.isScrollingNotifier.value) {
            _applyFit();
          }
        });
      }
    }
    if (event.depth != 0 || _locked || _controlsOnly) {
      _travel = null;
      return false;
    }
    final metrics = event.metrics;
    if (event is ScrollStartNotification) {
      _beganAtStart = metrics.extentBefore < .5;
      _beganAtEnd = metrics.extentAfter < .5;
      _travel = event.dragDetails != null && (_beganAtStart || _beganAtEnd)
          ? 0
          : null;
    } else if (_travel != null &&
        event is OverscrollNotification &&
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
        final strip = _strip;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              active != _scroll ||
              strip != _strip ||
              _locked ||
              _controlsOnly ||
              _pointers.isNotEmpty ||
              _turnTarget != null ||
              _zoomMotion.isAnimating ||
              _fitPending ||
              !active.hasClients ||
              active.position.isScrollingNotifier.value ||
              ModalRoute.isCurrentOf(context) != true) {
            return;
          }
          final edge = forward
              ? active.position.extentAfter
              : active.position.extentBefore;
          if (edge < .5) step(forward);
        });
      }
    }
    return false;
  }

  /// The original page visible to the reader, shared by request priority
  /// and the return to prose. Ignore slider previews and pending turns.
  int visiblePage() {
    final window = _visible.value;
    if (window.first > window.last) return _location.value.page;
    final page = _location.value.page.clamp(window.first, window.last);
    if (_strip == null &&
        _zoomed &&
        window.first != window.last &&
        _spread(window.first) == _spread(window.last)) {
      final exposed = _exposedPair(window.first, window.last);
      if (exposed != null) return page.clamp(exposed.first, exposed.last);
    }
    return page;
  }

  Widget _pagedContent(BuildContext context, int spread) {
    final first = _first(spread);
    final last = _last(spread);
    if (first == last) {
      final active = _scroll;
      return widget.pictures.page(
        first,
        trim: widget.trimBorders,
        filter: _filter,
        // The frame reports its unrotated aspect before asking how to
        // display it, so cropped and unknown-size pages need no extra read.
        quarterTurn: widget.options.imageQuarterTurn == 0
            ? null
            : () => mounted && active == _scroll
                  ? _pageTurn(first, widget.size)
                  : 0,
        zoomable: true,
        transform: _zoom,
        visibleWindow: _visible,
        preloadAhead: _ahead,
        priorityPage: visiblePage,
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
            trim: widget.trimBorders,
            filter: _filter,
            zoomable: true,
            transform: _zoom,
            visibleWindow: _visible,
            preloadAhead: _ahead,
            priorityPage: visiblePage,
            alignment: (page == first) != _rtl
                ? Alignment.centerRight
                : Alignment.centerLeft,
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
        children: [
          panel(first),
          const SizedBox(width: Space.xs),
          panel(last),
        ],
      ),
    );
  }

  Widget _pages(BuildContext context) {
    final physics = _locked
        ? const NeverScrollableScrollPhysics()
        : const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
    final strip = _strip;
    if (strip == null) {
      final controller = _scroll as PageController;
      final preload = _ahead;
      return PageView.builder(
        key: ObjectKey(controller),
        controller: controller,
        // PageView caches spreads on both sides. ChapterIllustrations limits
        // reads to the visible window and two following logical pages.
        allowImplicitScrolling: preload > 0,
        scrollCacheExtent: preload > 0
            ? ScrollCacheExtent.viewport(preload.toDouble())
            : null,
        reverse: _rtl != (Directionality.of(context) == TextDirection.rtl),
        physics: physics,
        itemCount: _spread(_count - 1) + 1,
        onPageChanged: (spread) {
          if (controller == _scroll) _changedPage(spread);
        },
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
          itemBuilder: (_, page) {
            final transform =
                strip.transformsWide && strip.ready(page, _pageRatio(page));
            return widget.pictures.page(
              page,
              trim: widget.trimBorders,
              filter: _filter,
              zoomable: true,
              strip: true,
              splitRightFirst: transform ? strip.rightFirst : null,
              quarterTurn: transform && strip.turn != 0
                  ? () => strip.turn
                  : null,
              transform: _zoom,
              visibleWindow: _visible,
              preloadAhead: _ahead,
              priorityPage: visiblePage,
              onAspect: _aspectListener(page),
            );
          },
        ),
      ),
    );
  }

  CheckedPopupMenuItem<String> _widePagesAction(BuildContext context) {
    final s = context.l10n;
    final available = _prepareSpreads();
    return CheckedPopupMenuItem<String>(
      value: 'wide-pages',
      enabled: available,
      checked: available && _widePages,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.readingFlowWidePages),
          if (!available)
            Text(
              s.readingFlowWideUnavailable,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  // Resolve only when opening or choosing from the menu. Slider previews and
  // halfway-through-a-swipe PageView notifications are not settled locations.
  _ToolPages? get _toolPages {
    if (_pageToolBusy ||
        _drag.value != null ||
        _turnTarget != null ||
        _fitPending ||
        _jumpDialog.active ||
        _pointers.isNotEmpty ||
        _zoomMotion.isAnimating ||
        widget.size.isEmpty ||
        _scroll.positions.length != 1 ||
        !_scroll.position.hasContentDimensions ||
        _scroll.position.isScrollingNotifier.value) {
      return null;
    }
    final focus = _location.value.page;
    if (_strip != null) {
      final visible = _visible.value;
      // A zoomed strip can pan past the original top page. Keep a specific
      // seek target whenever it is one of several short visible images.
      final page = focus.clamp(visible.first, visible.last);
      return (first: page, last: page);
    }
    final spread = _spread(focus);
    final position = (_scroll as PageController).page;
    if (position == null ||
        (position - spread).abs() * widget.size.width >= .5) {
      return null;
    }
    return _exposedPair(_first(spread), _last(spread));
  }

  _ToolPages? _exposedPair(int first, int last, {Size? viewport, bool? rtl}) {
    if (first != last && _zoomed) {
      final size = viewport ?? widget.size;
      final view = Rect.fromPoints(
        _zoom.toScene(Offset.zero),
        _zoom.toScene(size.bottomRight(Offset.zero)),
      );
      bool visible(int page) =>
          _panelArt(page, size, first, last, rtl ?? _rtl).overlaps(view);
      final a = visible(first);
      final b = visible(last);
      if (!a && !b) return null;
      if (!a) return (first: last, last: last);
      if (!b) return (first: first, last: first);
    }
    return (first: first, last: last);
  }

  List<PopupMenuItem<Object>> _pageTools(AppStrings s) {
    final pages = _toolPages;
    if (pages == null) {
      return [
        PopupMenuItem(enabled: false, child: Text(s.readingFlowPageText)),
      ];
    }
    return [
      for (var page = pages.first; page <= pages.last; page++)
        PopupMenuItem<Object>(
          value: (
            controller: _scroll,
            mode: widget.mode,
            focus: _location.value.page,
            pages: pages,
            page: page,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.readingFlowPageText),
              Row(
                children: [
                  if (pages.first != pages.last)
                    Icon(
                      (page == pages.first) != _rtl
                          ? Icons.arrow_left_rounded
                          : Icons.arrow_right_rounded,
                      textDirection: TextDirection.ltr,
                    ),
                  Flexible(
                    child: Text(
                      s.imageReaderPage(page + 1, _count),
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
    ];
  }

  Future<void> _openPageTool(_PageToolChoice choice) async {
    final open = widget.onPageTool;
    if (open == null ||
        !widget.chrome ||
        choice.controller != _scroll ||
        choice.mode != widget.mode ||
        choice.focus != _location.value.page ||
        choice.pages != _toolPages ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _pageToolBusy = true;
    try {
      await open(choice.page);
    } finally {
      _pageToolBusy = false;
    }
  }

  int _pageNumber(double fraction) => (fraction * (_count - 1)).round() + 1;

  Widget _pageActions(int page, int first, int last) => LayoutBuilder(
    builder: (context, box) {
      final s = context.l10n;
      final unit = MediaQuery.textScalerOf(context).scale(14);
      final pictures = widget.pictures;
      final mode = widget.mode;
      final controller = _scroll;
      final layout = _currentLayout;
      final canSave = widget.onSaveLayout != null;
      // The bar may be inset in landscape or a narrow desktop pane. Keep
      // the counter and chapters visible and fold only the tools that don't fit.
      final counterWidth = math.max(Space.target * 2, unit * 7 + Space.md);
      final settings = widget.onImageDisplay ?? widget.onSettings;
      final moreZoom = box.maxWidth < Space.target * 3 + counterWidth;
      final moreSettings =
          settings != null && box.maxWidth < Space.target * 4 + counterWidth;
      final overflow = moreZoom || moreSettings;
      final longLabel =
          box.maxWidth > 420 && box.maxWidth > Space.target * 4 + unit * 15;
      final zoom = _zoomed ? s.artDetailResetZoom : s.artDetailZoomIn;
      final modes = _imageModes(s);
      final icon = switch (widget.mode) {
        'rtl' => Icons.swipe_left_rounded,
        'webtoon' => Icons.view_day_outlined,
        _ => Icons.swipe_right_rounded,
      };
      // Scrubbing previews only the number. Keep the menu and its actions
      // bound to the actual spread until the seek commits.
      Widget counter(BuildContext context, double? drag, Widget? _) {
        final colors = Theme.of(context).colorScheme;
        final shown = drag == null ? page : _pageNumber(drag);
        final spoken = s.imageReaderPage(shown, _count);
        final label = first != last && drag == null
            ? s.imageReaderSpread(first + 1, last + 1, _count)
            : spoken;
        final half = _halfStops && drag == null
            ? (_secondHalf ? s.readingFlowSecondHalf : s.readingFlowFirstHalf)
            : null;
        final pageLabel = longLabel || _paired
            ? label
            : s.chapterRatio(shown, _count);
        final text = Text(
          half == null ? pageLabel : '$pageLabel\n$half',
          semanticsLabel: half == null ? label : '$label\n$half',
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: _count == 1
                ? colors.onSurfaceVariant
                : colors.onSecondaryContainer,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        if (_count == 1) return text;
        return Semantics(
          excludeSemantics: true,
          label: s.imageReaderJump,
          value: spoken,
          hint: _paired ? label : half,
          child: ReadingPillBadge(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.md,
              vertical: 6,
            ),
            child: text,
          ),
        );
      }

      return ReadingControlTray(
        padding: const EdgeInsets.symmetric(horizontal: Space.xs),
        child: Row(
          children: [
            IconButton(
              key: const Key('reader-chapters'),
              tooltip: s.chapters,
              onPressed: widget.onChapters,
              icon: const Icon(Icons.format_list_bulleted_rounded),
            ),
            Expanded(
              child: _count == 1
                  ? counter(context, null, null)
                  : CallbackShortcuts(
                      // Space normally turns a page in the reader. A focused button
                      // should keep its usual keyboard activation instead.
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.space):
                            _jumpToPage,
                      },
                      child: Tooltip(
                        message: s.imageReaderJump,
                        excludeFromSemantics: true,
                        child: TextButton(
                          key: const Key('reader-image-jump'),
                          onPressed: _jumpToPage,
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.standard,
                            minimumSize: const Size(0, Space.target),
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.xs,
                            ),
                            shape: const RoundedRectangleBorder(
                              borderRadius: Space.pill,
                            ),
                          ),
                          child: ValueListenableBuilder<double?>(
                            valueListenable: _drag,
                            builder: counter,
                          ),
                        ),
                      ),
                    ),
            ),
            if (!moreZoom)
              IconButton(
                tooltip: zoom,
                onPressed: _toggleZoom,
                icon: Icon(
                  _zoomed ? Icons.zoom_out_map_rounded : Icons.zoom_in_rounded,
                ),
              ),
            PopupMenuButton<Object>(
              // Bind even an online single-page menu to its original controller.
              // A pending menu result otherwise reaches the replacement widget.
              key: ValueKey((
                controller,
                layout,
                widget.bookLayout,
                canSave,
                widget.hasSavedLayout,
                widget.savingLayout,
                _paired ? (first, last) : null,
              )),
              tooltip:
                  overflow ||
                      widget.onPageTool != null ||
                      canSave ||
                      widget.onImageDisplay != null
                  ? s.readerActions
                  : [
                      s.imageReaderMode,
                      modes[widget.mode],
                    ].whereType<String>().join(' · '),
              icon: overflow
                  ? const Icon(Icons.more_vert_rounded)
                  : Icon(icon, semanticLabel: modes[widget.mode]),
              onSelected: (choice) {
                if (!mounted ||
                    !context.mounted ||
                    pictures != widget.pictures ||
                    mode != widget.mode ||
                    controller != _scroll ||
                    layout != _currentLayout ||
                    ModalRoute.of(context)?.isCurrent != true ||
                    WidgetsBinding.instance.lifecycleState !=
                        AppLifecycleState.resumed) {
                  return;
                }
                if (choice is _PageToolChoice) {
                  unawaited(_openPageTool(choice));
                  return;
                }
                if (choice is! String) return;
                switch (choice) {
                  case 'image-display':
                    widget.onImageDisplay?.call();
                  case 'save-layout':
                  case 'default-layout':
                    final reset = choice == 'default-layout';
                    if (widget.savingLayout ||
                        reset && !widget.hasSavedLayout) {
                      return;
                    }
                    widget.onSaveLayout?.call(reset ? null : layout);
                  case 'one-page':
                    _setSpread(false, _cover);
                  case 'two-pages':
                    _setSpread(true, true);
                  case 'pair-first':
                    _setSpread(true, false);
                  case 'wide-pages':
                    if (_paired && _layout != null) {
                      _setSpread(true, _cover, widePages: !_widePages);
                    }
                  case 'focus-first':
                  case 'focus-last':
                    if (first != last) {
                      _focusPanel(choice == 'focus-first' ? first : last);
                    }
                  case 'fit-page':
                    _setFit(_PageFit.contain);
                  case 'fit-width':
                    _setFit(_PageFit.width);
                  case 'fit-height':
                    _setFit(_PageFit.height);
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
                if (moreSettings && widget.onImageDisplay != null)
                  PopupMenuItem(
                    value: 'image-display',
                    child: Text(s.readingFlowImageDisplay),
                  ),
                if (widget.onPageTool != null) ...[
                  ..._pageTools(s),
                  const PopupMenuDivider(),
                ],
                if (widget.followSource case final automatic?)
                  CheckedPopupMenuItem(
                    value: 'source',
                    checked: automatic,
                    child: Text(s.imageReaderSourceLayout),
                  ),
                for (final entry in modes.entries)
                  CheckedPopupMenuItem(
                    value: entry.key,
                    checked:
                        widget.followSource != true && entry.key == widget.mode,
                    child: Text(entry.value),
                  ),
                if (_canPair) ...[
                  const PopupMenuDivider(),
                  CheckedPopupMenuItem(
                    value: 'one-page',
                    checked: !_paired,
                    child: Text(s.readingFlowSinglePage),
                  ),
                  if (_count > 2)
                    CheckedPopupMenuItem(
                      value: 'two-pages',
                      checked: _paired && _cover,
                      child: Text(s.readingFlowCoverFirst),
                    ),
                  CheckedPopupMenuItem(
                    value: 'pair-first',
                    checked: _paired && !_cover,
                    child: Text(s.readingFlowPairFirst),
                  ),
                  if (_paired) _widePagesAction(context),
                  if (_paired && first != last && _drag.value == null)
                    for (final panel in [first, last])
                      PopupMenuItem(
                        value: panel == first ? 'focus-first' : 'focus-last',
                        child: Text(s.readingFlowFocusPage(panel + 1)),
                      ),
                ],
                if (_strip == null) ...[
                  const PopupMenuDivider(),
                  CheckedPopupMenuItem(
                    value: 'fit-page',
                    checked: _fit == _PageFit.contain && !_manualZoom,
                    child: Text(_PageFit.contain.label(s)),
                  ),
                  CheckedPopupMenuItem(
                    value: 'fit-width',
                    checked: _fit == _PageFit.width && !_manualZoom,
                    child: Text(_PageFit.width.label(s)),
                  ),
                  CheckedPopupMenuItem(
                    value: 'fit-height',
                    checked: _fit == _PageFit.height && !_manualZoom,
                    child: Text(_PageFit.height.label(s)),
                  ),
                ],
                if (canSave) ...[
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'save-layout',
                    enabled: !widget.savingLayout,
                    child: Text(s.readingFlowSaveLayout),
                  ),
                  if (widget.hasSavedLayout)
                    PopupMenuItem(
                      value: 'default-layout',
                      enabled: !widget.savingLayout,
                      child: Text(s.readingFlowDefaultLayout),
                    ),
                ],
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'zoom-in',
                  enabled: _zoom.value.getMaxScaleOnAxis() < 4,
                  child: Text(s.artDetailZoomIn),
                ),
                if (_zoomed)
                  PopupMenuItem(
                    value: 'zoom-out',
                    child: Text(s.artDetailZoomOut),
                  ),
                if (moreZoom && _zoomed && (_strip != null || _split))
                  PopupMenuItem(value: 'zoom', child: Text(zoom)),
                if (widget.onSettings != null &&
                    (moreSettings || widget.onImageDisplay != null))
                  PopupMenuItem(
                    value: 'settings',
                    child: Text(s.readerSettings),
                  ),
              ],
            ),
            if (!moreSettings && settings != null)
              IconButton(
                onPressed: settings,
                tooltip: widget.onImageDisplay == null
                    ? s.readerSettings
                    : s.readingFlowImageDisplay,
                icon: const Icon(Icons.tune_rounded),
              ),
          ],
        ),
      );
    },
  );

  Widget _controls(BuildContext context) {
    final s = context.l10n;
    final single = _count == 1;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 360 || size.height < 460;
    final horizontal = compact ? Space.sm : Space.md;
    return ReadingBottomBar(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          compact ? Space.xs : Space.sm,
          horizontal,
          compact ? Space.sm : Space.md,
        ),
        child: ListenableBuilder(
          listenable: Listenable.merge([_location, _panRoom]),
          builder: (context, _) {
            final current = _location.value;
            final value = single ? _fraction : current.page / (_count - 1);
            final spread = _spread(current.page);
            final first = _first(spread);
            final last = _last(spread);
            final room = _panRoom.value;
            final split = _halfStops;
            final atStart =
                current.start &&
                (split ? !_secondHalf : !room.up && !room.back);
            final atEnd =
                current.end &&
                (split ? _secondHalf : !room.down && !room.ahead);
            final next = split && !atEnd
                ? (_secondHalf ? s.nextPage : s.readingFlowSecondHalf)
                : !atEnd
                ? (_strip != null || room.down
                      ? s.imageReaderScreenDown
                      : room.ahead
                      ? (_rtl ? s.readingFlowPanLeft : s.readingFlowPanRight)
                      : _paired
                      ? s.imageReaderNextSpread
                      : s.nextPage)
                : !widget.lastChapter
                ? s.nextChapter
                : widget.returnToText
                ? s.imageReaderText
                : s.bookFinish;
            final previous = atStart
                ? s.previousChapter
                : split
                ? (_secondHalf ? s.readingFlowFirstHalf : s.imageReaderPrevious)
                : _strip != null || room.up
                ? s.imageReaderScreenUp
                : room.back
                ? (_rtl ? s.readingFlowPanRight : s.readingFlowPanLeft)
                : _paired
                ? s.imageReaderPreviousSpread
                : s.imageReaderPrevious;
            final direction = _strip == null
                ? (_rtl ? TextDirection.rtl : TextDirection.ltr)
                : Directionality.of(context);
            final scrub = !single || !(current.start && current.end);
            Widget slider(double at) => SliderTheme(
              data: readingSliderTheme(context),
              child: Slider(
                key: const Key('reader-image-pages'),
                value: at,
                divisions: !single && _count <= 40 ? _count - 1 : null,
                semanticFormatterCallback: (v) => single
                    ? s.readerProgressPercent((v * 100).round())
                    : s.imageReaderPage(_pageNumber(v), _count),
                onChanged: (v) => _drag.value = v,
                onChangeEnd: (v) {
                  _drag.value = null;
                  seek(v, startOfPage: true);
                  _queueLayout();
                },
              ),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ReadingControlTray(
                  padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                  child: Directionality(
                    textDirection: direction,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: previous,
                          onPressed: atStart && widget.firstChapter
                              ? null
                              : () => step(false),
                          icon: Icon(
                            _strip == null && (split || !room.up)
                                ? Icons.arrow_back_rounded
                                : Icons.arrow_upward_rounded,
                            size: 20,
                          ),
                        ),
                        if (scrub) ...[
                          Expanded(
                            child: single && _strip != null
                                ? ListenableBuilder(
                                    listenable: Listenable.merge([
                                      _scroll,
                                      _drag,
                                    ]),
                                    builder: (context, _) {
                                      final position = _drag.value ?? _fraction;
                                      return Row(
                                        children: [
                                          Expanded(child: slider(position)),
                                          ExcludeSemantics(
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 64,
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsetsDirectional.only(
                                                      end: Space.xs,
                                                    ),
                                                child: Text(
                                                  s.readerProgressPercent(
                                                    (position * 100).round(),
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .labelMedium
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        fontFeatures: const [
                                                          FontFeature.tabularFigures(),
                                                        ],
                                                      ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  )
                                : ValueListenableBuilder<double?>(
                                    valueListenable: _drag,
                                    builder: (_, drag, _) =>
                                        slider(drag ?? value),
                                  ),
                          ),
                          IconButton(
                            tooltip: next,
                            onPressed: () => step(true),
                            icon: Icon(
                              atEnd && widget.lastChapter
                                  ? (widget.returnToText
                                        ? Icons.subject_rounded
                                        : Icons.done_rounded)
                                  : _strip == null && (split || !room.down)
                                  ? Icons.arrow_forward_rounded
                                  : Icons.arrow_downward_rounded,
                              size: 20,
                            ),
                          ),
                        ] else
                          Expanded(
                            child: TextButton(
                              onPressed: () => step(true),
                              child: Text(
                                next,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: compact ? Space.xs : Space.sm),
                _pageActions(current.page + 1, first, last),
              ],
            );
          },
        ),
      ),
    );
  }

  // The printable plus key uses its Unicode logical key ID.
  static const _plusKey = LogicalKeyboardKey(0x2b);

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (_count > 1)
        const SingleActivator(LogicalKeyboardKey.keyG, includeRepeats: false):
            _jumpToPage,
      for (final key in [
        LogicalKeyboardKey.equal,
        LogicalKeyboardKey.numpadAdd,
        _plusKey,
      ])
        SingleActivator(key): () => _adjustZoom(1.25),
      const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
          _adjustZoom(1.25),
      const SingleActivator(_plusKey, shift: true): () => _adjustZoom(1.25),
      for (final key in [
        LogicalKeyboardKey.minus,
        LogicalKeyboardKey.numpadSubtract,
      ])
        SingleActivator(key): () => _adjustZoom(.8),
      const SingleActivator(LogicalKeyboardKey.digit0): _resetView,
      const SingleActivator(LogicalKeyboardKey.numpad0): _resetView,
      if (_strip == null) ...{
        const SingleActivator(LogicalKeyboardKey.keyW): () =>
            _setFit(_PageFit.width),
        const SingleActivator(LogicalKeyboardKey.keyH): () =>
            _setFit(_PageFit.height),
      },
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

  Widget _pageIndicator(BuildContext context) => IgnorePointer(
    child: SafeArea(
      top: false,
      minimum: const EdgeInsets.all(Space.sm),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ListenableBuilder(
          listenable: Listenable.merge([_location, _visible]),
          builder: (context, _) {
            final s = context.l10n;
            final theme = Theme.of(context);
            final page = _zoomed ? visiblePage() : _location.value.page;
            final spread = _spread(page);
            final first = _first(spread);
            final last = _last(spread);
            final pair = first != last && !_zoomed;
            final half = _halfStops
                ? (_secondHalf
                      ? s.readingFlowSecondHalf
                      : s.readingFlowFirstHalf)
                : null;
            final label = pair
                ? s.imageReaderSpread(first + 1, last + 1, _count)
                : s.imageReaderPage(page + 1, _count);
            final number = pair ? label : s.chapterRatio(page + 1, _count);
            return ReadingPillBadge(
              backgroundColor: theme.colorScheme.inverseSurface,
              padding: const EdgeInsets.symmetric(
                horizontal: Space.sm,
                vertical: Space.xs,
              ),
              child: Text(
                half == null ? number : '$number\n$half',
                semanticsLabel: half == null ? label : '$label\n$half',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onInverseSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _viewport(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (widget.options.imageBackgroundRgb >= 0)
        ColoredBox(
          color: Color(0xff000000 | widget.options.imageBackgroundRgb),
        ),
      Listener(
        key: const Key('reader-image-surface'),
        onPointerDown: (event) {
          _halfSwipe =
              _halfStops && _pointers.isEmpty && (!_manualZoom || !_zoomed)
              ? event
              : null;
          _pointer(event.pointer, true);
        },
        onPointerCancel: (event) {
          _halfSwipe = null;
          _cancelDoubleTap();
          _pointer(event.pointer, false);
        },
        onPointerUp: _release,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: _tap,
          onDoubleTapDown: _doubleTapEnabled
              ? (details) => _doubleTap = details.localPosition
              : null,
          onDoubleTap: _doubleTapEnabled ? _finishDoubleTap : null,
          onDoubleTapCancel: _doubleTapEnabled ? _cancelDoubleTap : null,
          child: InteractiveViewer(
            // A previous chapter's inertial pan must end with its controller.
            key: ObjectKey(_scroll),
            transformationController: _zoom,
            minScale: 1,
            maxScale: 4,
            panEnabled: _zoomed && (!_halfStops || _manualZoom),
            scaleEnabled: _locked || _strip == null,
            onInteractionStart: (_) {
              _panY = _strip != null && _zoomed
                  ? _zoom.value.storage[13]
                  : null;
            },
            onInteractionUpdate: _updateInteraction,
            onInteractionEnd: (_) => _panY = null,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: _pages(context),
            ),
          ),
        ),
      ),
      if (widget.chrome)
        Positioned(bottom: 0, left: 0, right: 0, child: _controls(context))
      else if (widget.options.showImagePageNumber)
        _pageIndicator(context),
    ],
  );
}
