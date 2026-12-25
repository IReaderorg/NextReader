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
    required this.onBoundary,
  });
  final ChapterBody content;
  final ChapterIllustrations? pictures;
  final double initialFraction;
  final bool transitions;
  final ValueChanged<PageProgress> onProgress;
  final ValueChanged<ReadingAction> onBoundary;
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
  double _overscroll = 0;
  int _revision = 0;

  @override
  void didUpdateWidget(PagedChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    final focus = widget.content.focus;
    if (!widget.content.followFocus ||
        focus == null ||
        (oldWidget.content.followFocus && focus == oldWidget.content.focus) ||
        oldWidget.content.text != widget.content.text) {
      return;
    }
    // A new spoken passage changes the target, not the measured typography.
    _offset = focus.start;
    _picture = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !widget.content.followFocus ||
          widget.content.focus != focus) {
        return;
      }
      final page = _pages?.pageAt(focus.start);
      if (page != null && page != _page && _controller?.hasClients == true) {
        _controller!.jumpToPage(page);
        _offset = focus.start;
      }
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
    if (pages == null) return;
    _page = page;
    final start = pages.range(page).start;
    // Keep the exact anchor through repeated toolbar, font and viewport changes.
    // Only an intentional page turn should replace it with a new page boundary.
    if (!reflow || _offset == null) {
      _offset = start;
      _picture = pages.imageAt(page);
    }
    final fraction = pages.count == 1
        ? widget.initialFraction
        : widget.pictures != null
        ? pages.illustratedFraction(page)
        : page == pages.count - 1
        ? 1.0
        : start / widget.content.text.length;
    widget.onProgress((page: page, count: pages.count, fraction: fraction));
  }

  int _pageAt(ChapterPages pages, double value) => widget.pictures == null
      ? pages.pageAt(_position(value))
      : pages.illustratedPage(value);

  void seek(double value) {
    final pages = _pages;
    if (pages != null && _controller?.hasClients == true) {
      _controller!.jumpToPage(_pageAt(pages, value));
    }
  }

  Future<void> step(bool forward) async {
    final pages = _pages;
    final controller = _controller;
    if (pages == null || controller == null || !controller.hasClients) return;
    final target = _page + (forward ? 1 : -1);
    if (target < 0 || target >= pages.count) {
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
    } else if (widget.transitions && !MediaQuery.disableAnimationsOf(context)) {
      await controller.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      controller.jumpToPage(target);
    }
  }

  void _arrange(_Measure measure) {
    if (_measure == measure) return;
    final pictures = measure.pictures;
    if (_measure?.text != measure.text || _measure?.pictures != pictures) {
      _picture = null;
      _offset =
          widget.content.focus?.start ??
          (pictures == null ? _position(widget.initialFraction) : null);
    }
    _measure = measure;
    final revision = ++_revision;
    final old = _controller;
    _pages = null;
    _controller = null;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _layout =
        paginateChapter(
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
        ).then((pages) {
          if (mounted && revision == _revision) {
            _pages = pages;
            _page = _picture != null
                ? pages.pageForImage(_picture!)
                : _offset == null
                ? _pageAt(pages, widget.initialFraction)
                : pages.pageAt(_offset!);
            _controller = PageController(initialPage: _page, keepPage: false);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && revision == _revision) {
                _changed(_page, reflow: true);
              }
            });
          }
          return pages;
        });
  }

  // SelectableText may claim horizontal gestures before PageView. Fall back
  // only for an immediate one-finger swipe that the pager did not start.
  PointerDownEvent? _finger;
  bool _moving = false;

  void _down(PointerDownEvent event) {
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
      _finger = null;
      _overscroll = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _overscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      if (_overscroll.abs() > 60) {
        final forward = _overscroll > 0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            widget.onBoundary(
              forward ? ReadingAction.forward : ReadingAction.backward,
            );
          }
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
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: LoadingSpinner());
          }
          if (snapshot.hasError || _pages == null) {
            return SingleChildScrollView(
              child: widget.pictures?.flow(widget.content) ?? widget.content,
            );
          }
          final pages = _pages!;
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
                  return SingleChildScrollView(
                    primary: false,
                    child: widget.content.window(pages.range(page)),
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
