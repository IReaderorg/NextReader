import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/reading_bottom_bar.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';

typedef _Location = ({int page, bool start, bool end});

/// The engine supplies dimensions before any image bytes. Lay out a strip once
/// per viewport, so a seek can jump directly past unread, undecoded panels.
class _Strip {
  _Strip(ChapterIllustrations chapter, Size viewport)
    : width = math.min(viewport.width, 960.0) {
    for (final item in chapter.images.items) {
      // Keep extreme aspect ratios inside a finite layout. The image itself
      // is fitted proportionally and decoded under the regular reader limit.
      // Some online catalogs omit dimensions. Reserve a stable portrait slot
      // while the first visible frame is fetched and fit it without cropping.
      final height = (item.width > 0 && item.height > 0
          ? width * item.height / item.width
          : width * 4 / 3).clamp(1.0, 32768.0);
      offsets.add(offsets.last + height);
    }
    extent = math.max(0.0, offsets.last - viewport.height);
  }

  final double width;
  final offsets = <double>[0];
  late final double extent;

  int get count => offsets.length - 1;
  double height(int page) => offsets[page + 1] - offsets[page];
  double start(int page) => math.min(offsets[page], extent);

  _Location location(double pixels) {
    final atEnd = extent - pixels < .5;
    var low = 0;
    var high = count;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (offsets[mid] <= pixels + .001) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return (
      page: atEnd && extent > .5 ? count - 1 : low,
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
    final page = logical.floor();
    return math.min(extent, offsets[page] + (logical - page) * height(page));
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

class ImageChapterViewerState extends State<ImageChapterViewer> {
  late ScrollController _scroll;
  _Strip? _strip;
  final _location = ValueNotifier<_Location>((page: 0, start: true, end: true));
  final _drag = ValueNotifier<double?>(null);
  final _zoom = TransformationController();
  final _pointers = <int>{};
  Offset? _doubleTap;
  bool _zoomed = false;
  double? _travel;
  bool _beganAtStart = false, _beganAtEnd = false;
  late double _fraction;

  int get _count => widget.pictures.images.items.length;
  bool get _rtl => widget.mode == 'rtl';
  bool get _locked => _zoomed || _pointers.length > 1;
  bool get _animate =>
      widget.options.animate && !MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _zoom.addListener(_zoomChanged);
    _configure(widget.initialFraction);
  }

  @override
  void didUpdateWidget(ImageChapterViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.pictures != widget.pictures;
    final switched =
        (oldWidget.mode == 'webtoon') != (widget.mode == 'webtoon');
    // Reversing the pager needs no new controller or image read.
    if (!changed && !switched && oldWidget.size == widget.size) return;
    final old = _scroll;
    old.removeListener(_scrolled);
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
    if (widget.mode == 'webtoon') {
      final strip = _Strip(widget.pictures, widget.size);
      _strip = strip;
      final offset = page == null ? strip.resume(_fraction) : strip.start(page);
      if (strip.extent <= .5) {
        // A wide, short strip may fit in a landscape or desktop viewport.
        // Changing layout alone should never reset the saved position.
        _location.value = (
          page: page ?? (_fraction * (_count - 1)).round(),
          start: true,
          end: true,
        );
      } else {
        _location.value = strip.location(offset);
        if (page != null) _fraction = strip.progress(offset, _location.value);
      }
      _scroll = ScrollController(
        initialScrollOffset: offset,
        keepScrollOffset: false,
      )..addListener(_scrolled);
    } else {
      _strip = null;
      final initial = page ?? (_fraction * (_count - 1)).round();
      _location.value = _pagedLocation(initial);
      if (page != null && _count > 1) _fraction = page / (_count - 1);
      _scroll = PageController(initialPage: initial, keepPage: false);
    }
  }

  _Location _pagedLocation(int page) =>
      (page: page, start: page == 0, end: page == _count - 1);

  @override
  void dispose() {
    _scroll.dispose();
    _zoom.dispose();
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
    _location.value = current;
    _record(strip.progress(pixels, current));
  }

  void _changedPage(int page) {
    _location.value = _pagedLocation(page);
    if (_count > 1) _record(page / (_count - 1));
  }

  void _resetZoom() {
    if (_zoomed) _zoom.value = Matrix4.identity();
  }

  void _zoomChanged() {
    final active = _zoom.value.getMaxScaleOnAxis() > 1.001;
    if (active != _zoomed) setState(() => _zoomed = active);
  }

  void _toggleZoom([Offset? point]) {
    if (_zoomed) {
      _resetZoom();
      return;
    }
    final size = widget.size;
    final center = point ?? size.center(Offset.zero);
    _zoom.value = Matrix4.diagonal3Values(2, 2, 1)
      ..setTranslationRaw(-center.dx, -center.dy, 0);
  }

  void _pointer(int id, bool down) {
    final locked = _locked;
    if (down) {
      _pointers.add(id);
    } else {
      _pointers.remove(id);
    }
    if (_locked != locked) {
      _travel = null;
      setState(() {});
    }
  }

  void _tap(TapUpDetails details) {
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
      _scroll.jumpTo(strip.resume(fraction.clamp(0.0, 1.0)));
    }
  }

  void seek(double value, {bool startOfPage = false}) {
    if (!_scroll.hasClients) return;
    _resetZoom();
    final page = (value * (_count - 1)).round().clamp(0, _count - 1);
    final strip = _strip;
    if (strip == null) {
      (_scroll as PageController).jumpToPage(page);
    } else {
      _scroll.jumpTo(
        _count == 1 || (!startOfPage && value == 1)
            ? value * strip.extent
            : strip.start(page),
      );
    }
  }

  void step(bool forward) {
    if (!_scroll.hasClients) return;
    _resetZoom();
    final current = _location.value;
    if (forward ? current.end : current.start) {
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
      return;
    }
    const duration = Duration(milliseconds: 220);
    final strip = _strip;
    if (strip != null) {
      final delta = _scroll.position.viewportDimension * (forward ? .85 : -.85);
      final next = (_scroll.offset + delta).clamp(0.0, strip.extent);
      if (_animate) {
        unawaited(
          _scroll.animateTo(next, duration: duration, curve: Curves.easeOutCubic),
        );
      } else {
        _scroll.jumpTo(next);
      }
    } else {
      final controller = _scroll as PageController;
      final next = current.page + (forward ? 1 : -1);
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
        itemCount: _count,
        onPageChanged: _changedPage,
        itemBuilder: (_, page) => widget.pictures.page(page, zoomable: true),
      );
    }
    return Center(
      child: SizedBox(
        width: strip.width,
        child: ListView.builder(
          key: ObjectKey(_scroll),
          controller: _scroll,
          padding: EdgeInsets.zero,
          physics: physics,
          addAutomaticKeepAlives: false,
          itemCount: _count,
          itemExtentBuilder: (page, _) =>
              page < _count ? strip.height(page) : null,
          itemBuilder: (_, page) => widget.pictures.page(page, zoomable: true),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final s = context.l10n;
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
    final single = _count == 1;
    return ReadingBottomBar(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          _location,
          _drag,
          if (single && _strip != null) _scroll,
        ]),
        builder: (context, _) {
          final current = _location.value;
          final value =
              _drag.value ?? (single ? _fraction : current.page / (_count - 1));
          int number(double fraction) => (fraction * (_count - 1)).round() + 1;
          final page = number(value);
          final next = !current.end
              ? s.nextPage
              : !widget.lastChapter
              ? s.nextChapter
              : widget.returnToText
              ? s.imageReaderText
              : s.bookFinish;
          final previous =
              current.start ? s.previousChapter : s.imageReaderPrevious;
          final direction = _strip == null
              ? (_rtl ? TextDirection.rtl : TextDirection.ltr)
              : Directionality.of(context);
          final scrub = !(current.start && current.end);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  IconButton(
                    key: const Key('reader-chapters'),
                    tooltip: s.chapters,
                    onPressed: widget.onChapters,
                    icon: const Icon(Icons.format_list_bulleted_rounded),
                  ),
                  Expanded(
                    child: Text(
                      MediaQuery.sizeOf(context).width > 420
                          ? s.imageReaderPage(page, _count)
                          : s.chapterRatio(page, _count),
                      semanticsLabel: s.imageReaderPage(page, _count),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: _zoomed ? s.artDetailResetZoom : s.artDetailZoomIn,
                    onPressed: () => _toggleZoom(),
                    icon: Icon(
                      _zoomed ? Icons.zoom_out_map_rounded : Icons.zoom_in_rounded,
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: s.imageReaderMode,
                    icon: Icon(icon, semanticLabel: modes[widget.mode]),
                    onSelected: widget.onMode,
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
                          checked: widget.followSource != true &&
                              entry.key == widget.mode,
                          child: Text(entry.value),
                        ),
                    ],
                  ),
                  if (widget.onSettings != null)
                    IconButton(
                      onPressed: widget.onSettings,
                      tooltip: s.readerSettings,
                      icon: const Icon(Icons.tune_rounded),
                    ),
                ],
              ),
              Directionality(
                textDirection: direction,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: previous,
                      onPressed: current.start && widget.firstChapter
                          ? null
                          : () => step(false),
                      icon: Icon(_strip == null
                          ? Icons.arrow_back_rounded
                          : Icons.arrow_upward_rounded),
                    ),
                    if (scrub) ...[
                      Expanded(
                        child: Slider(
                          key: const Key('reader-image-pages'),
                          value: value,
                          divisions: !single && _count <= 40 ? _count - 1 : null,
                          semanticFormatterCallback: (v) => single
                              ? s.readerProgressPercent((v * 100).round())
                              : s.imageReaderPage(number(v), _count),
                          onChanged: (v) => _drag.value = v,
                          onChangeEnd: (v) {
                            _drag.value = null;
                            seek(v, startOfPage: true);
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: next,
                        onPressed: () => step(true),
                        icon: Icon(
                          current.end && widget.lastChapter
                              ? (widget.returnToText
                                  ? Icons.subject_rounded
                                  : Icons.done_rounded)
                              : _strip == null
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
  Widget build(BuildContext context) => Stack(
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
