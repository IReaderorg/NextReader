import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show Image;

import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/controls.dart' show notify;
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../library/domain/library.dart';
import 'reader_navigation.dart';

// A very narrow image must not stretch a section to millions of logical
// pixels. Keep its proportions inside a bounded box, even while retrying.
const _displayEdge = 2048;
const _lowMemoryEdge = 1024;

/// One snapshot for an entire section. The owner provides UTF-16 boundaries
/// for the exact text on screen. Images never insert characters into prose.
typedef ChapterIllustrations = ({
  int bookId,
  int index,
  ChapterImages images,
  bool prepared,
  ChapterImageReader? reader,
  ChapterImageRequests requests,
});

extension IllustratedContent on ChapterIllustrations {
  int offsetOf(int ordinal) {
    final item = images.items[ordinal];
    return prepared ? item.preparedOffset! : item.offset;
  }

  Widget page(
    int ordinal, {
    bool zoomable = false,
    bool strip = false,
    bool? splitRightFirst,
    bool trim = false,
    Alignment alignment = Alignment.center,
    ValueListenable<({int first, int last})>? visibleWindow,
    int Function()? priorityPage,
    Listenable? transform,
    ColorFilter? filter,
    int Function()? quarterTurn,
    void Function(int page, double heightOverWidth)? onAspect,
  }) => _Illustration(
    this,
    ordinal,
    zoomable,
    strip,
    onAspect,
    alignment,
    visibleWindow,
    priorityPage,
    transform,
    filter,
    trim && reader is ChapterImagePreviewReader,
    quarterTurn,
    splitRightFirst,
  );

  Widget flow(ChapterBody content) {
    final children = <Widget>[];
    final window = content.sequentialWindows();
    var start = 0;
    for (final (ordinal, item) in images.items.indexed) {
      final end = offsetOf(ordinal);
      if (end > start) {
        children.add(window(TextRange(start: start, end: end)));
      }
      children.add(
        ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: Space.target,
            maxHeight: _displayEdge.toDouble(),
          ),
          child: AspectRatio(
            aspectRatio: item.width > 0 && item.height > 0
                ? item.width / item.height
                : .75,
            child: page(ordinal),
          ),
        ),
      );
      start = end;
    }
    if (start < content.text.length) {
      children.add(window(TextRange(start: start, end: content.text.length)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// One limit across all mounted sections. A seek drops queued slots before
/// asking for the next screen. An in-flight read keeps its lane until done.
final class ChapterImageRequests {
  ChapterImageRequests({this.readOnline, this.onPageStatus});

  // Only for the online viewer. Its engine checks image sizes at fetch time.
  final Future<Uint8List> Function(
    int chapter,
    int page,
    String revision,
    bool Function() visible,
    void Function(Future<void> Function()) onCancel,
  )?
  readOnline;
  final void Function(int chapter, int page, String revision, bool ready)?
  onPageStatus;

  final _waiting = <_IllustrationState>{};
  final _active = <(int, int, int, String, bool)>{};
  bool _scheduled = false;
  bool _lowMemory = false;
  bool get lowMemory => _lowMemory;
  bool _trimUnsupported = false;
  bool get trimUnsupported => _trimUnsupported;

  void trimMemory() {
    if (_lowMemory) return;
    _lowMemory = true;
    _waiting.removeWhere((slot) => !slot._eligible);
  }

  void _enqueue(_IllustrationState slot) {
    _waiting.add(slot);
    _schedule();
  }

  int get _limit => _lowMemory ? 1 : 2;

  void _schedule() {
    if (_scheduled || _active.length >= _limit || _waiting.isEmpty) return;
    // Collect sibling post-frame callbacks and settled online timers before
    // giving a lane to whichever edge of the viewport was built first.
    _scheduled = true;
    Timer.run(_pump);
  }

  _IllustrationState? _next() {
    _IllustrationState? first;
    for (final slot in _waiting) {
      if (!slot._eligible) return slot; // Discard before touching its widget.
      if (_active.contains(slot._readKey)) continue;
      first ??= slot;
      if (_waiting.length == 1 || slot._priority) return slot;
    }
    return first;
  }

  void _pump() {
    _scheduled = false;
    while (_active.length < _limit && _waiting.isNotEmpty) {
      final next = _next();
      if (next == null) return;
      _waiting.remove(next);
      if (!next._eligible) continue;
      // An immediate reversal can remount the same page while cancellation
      // is pending. Never send two concurrent reads for the same variant.
      final key = next._readKey;
      _active.add(key);
      unawaited(
        next._read().whenComplete(() {
          _active.remove(key);
          _schedule();
        }),
      );
    }
  }
}

class _Illustration extends StatefulWidget {
  _Illustration(
    this.section,
    this.ordinal,
    this.zoomable,
    this.strip,
    this.onAspect,
    this.alignment,
    this.visibleWindow,
    this.priorityPage,
    this.transform,
    this.filter,
    this.trim,
    this.quarterTurn,
    this.splitRightFirst,
  ) : super(key: ValueKey((section, ordinal, trim)));

  final ChapterIllustrations section;
  final int ordinal;
  final bool zoomable;
  final bool strip;
  final bool? splitRightFirst;
  final bool trim;
  final Alignment alignment;
  final ValueListenable<({int first, int last})>? visibleWindow;
  final int Function()? priorityPage;
  final Listenable? transform;
  final ColorFilter? filter;
  final int Function()? quarterTurn;
  final void Function(int page, double heightOverWidth)? onAspect;
  ChapterImage get item => section.images.items[ordinal];

  @override
  State<_Illustration> createState() => _IllustrationState();
}

/// Borrow the image for this frame only. The enclosing Image owns disposal.
class _SplitStripPainter extends CustomPainter {
  const _SplitStripPainter(this.image, this.rightFirst, this.quality);

  final ui.Image image;
  final bool rightFirst;
  final FilterQuality quality;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final half = image.width / 2;
    final middle = size.height / 2;
    final paint = Paint()
      ..filterQuality = quality
      ..isAntiAlias = false;
    void draw(bool right, double top, double bottom) {
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(right ? half : 0, 0, half, image.height.toDouble()),
        Rect.fromLTRB(0, top, size.width, bottom),
        paint,
      );
    }

    draw(rightFirst, 0, middle);
    draw(!rightFirst, middle, size.height);
  }

  @override
  bool shouldRepaint(_SplitStripPainter old) =>
      image != old.image ||
      rightFirst != old.rightFirst ||
      quality != old.quality;
}

class _IllustrationState extends State<_Illustration>
    with WidgetsBindingObserver {
  ScrollPosition? _scroll;
  ModalRoute<dynamic>? _route;
  ScrollPosition? _retryScroll;
  Rect? _retryArea;
  bool _decoded = false, _reported = false;
  bool _trimmed = false;
  ResizeImage? _image;
  ({Size size, double density})? _decodedFor;
  double? _frameAspect;
  bool _frameFitsLowMemory = false;
  BoxFit _fit = BoxFit.contain;
  bool _queued = false, _visible = false, _failed = false, _enabled = false;
  bool _reading = false;
  int _revision = 0;
  Timer? _settle;
  Future<void> Function()? _cancelPending;

  (int, int, int, String, bool) get _readKey {
    final part = widget.section;
    return (
      part.bookId,
      part.index,
      widget.item.sequence,
      part.images.revision,
      widget.trim && !part.requests.trimUnsupported,
    );
  }

  bool get _priority =>
      widget.priorityPage == null || widget.priorityPage!() == widget.ordinal;

  bool get _inWindow {
    final window = widget.visibleWindow?.value;
    return window == null ||
        widget.ordinal >= window.first && widget.ordinal <= window.last;
  }

  bool get _active =>
      _route?.isCurrent != false &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _eligible => mounted && _visible && _enabled && _inWindow && _active;
  bool get _keepLocalRead =>
      _reading &&
      widget.section.reader != null &&
      _enabled &&
      _active &&
      !widget.section.requests.lowMemory;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.visibleWindow?.addListener(_windowChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _enabled = TickerMode.valuesOf(context).enabled;
    // Both image viewers publish a shared range. Inline illustrations still
    // use their surrounding prose viewport.
    final position = widget.visibleWindow == null
        ? Scrollable.maybeOf(context)?.position
        : null;
    if (position != _scroll) {
      _scroll?.removeListener(_check);
      _scroll = position;
      _scroll?.addListener(_check);
    }
    if (_failed && _visible) _watchRetry();
    if (!_enabled || !_active) _suspend();
    _check();
  }

  @override
  void didUpdateWidget(_Illustration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visibleWindow != widget.visibleWindow) {
      oldWidget.visibleWindow?.removeListener(_windowChanged);
      widget.visibleWindow?.addListener(_windowChanged);
    }
    if (_failed && _visible && oldWidget.transform != widget.transform) {
      oldWidget.transform?.removeListener(_check);
      widget.transform?.addListener(_check);
    }
    _check();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (state == AppLifecycleState.inactive) {
      _suspend();
    } else if (_visible || _reading) {
      _hide();
    }
  }

  // A transient sheet may still show the underlying page. Keep its frame,
  // but stop queued work and reject late requests until the route returns.
  void _suspend() {
    if (_image == null) {
      if (_reading ||
          _settle != null ||
          widget.section.requests._waiting.contains(this)) {
        _clear();
      }
    } else {
      _settle?.cancel();
      _settle = null;
    }
  }

  @override
  void didHaveMemoryPressure() {
    widget.section.requests.trimMemory();
    if (!_eligible || !_onScreen()) {
      _hide();
      return;
    }
    final image = _image;
    if (image != null) {
      _settle?.cancel();
      _settle = null;
    }
    // A fit request can be larger than the delivered image. When the
    // existing frame callback already observed a small frame, keep it.
    if (image == null ||
        _frameFitsLowMemory ||
        (image.width ?? 0) <= _lowMemoryEdge &&
            (image.height ?? 0) <= _lowMemoryEdge) {
      return;
    }
    // Release the large decode without another file read or network request.
    // Reuse the same compressed bytes for the reduced visible image.
    unawaited(image.evict());
    setState(() {
      _image = ResizeImage(
        image.imageProvider,
        width: math.min(image.width ?? _lowMemoryEdge, _lowMemoryEdge),
        height: math.min(image.height ?? _lowMemoryEdge, _lowMemoryEdge),
        policy: ResizeImagePolicy.fit,
      );
    });
  }

  @override
  void dispose() {
    _stopWatchingRetry();
    _clear();
    widget.visibleWindow?.removeListener(_windowChanged);
    _scroll?.removeListener(_check);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _clear() {
    _revision++;
    _reading = false;
    _settle?.cancel();
    _settle = null;
    final cancel = _cancelPending;
    _cancelPending = null;
    if (cancel != null) {
      unawaited(Future<void>.sync(cancel).catchError((Object _) {}));
    }
    widget.section.requests._waiting.remove(this);
    final image = _image;
    if (image != null) unawaited(image.evict());
    _image = null;
    _decodedFor = null;
    _frameAspect = null;
    _frameFitsLowMemory = false;
    _trimmed = false;
    _decoded = _reported = false;
  }

  void _hide() {
    // A kept-alive page still observes the shared window. Release its
    // per-gesture listeners and re-place the guarded button on re-entry.
    if (_failed && _visible) _stopWatchingRetry();
    _visible = false;
    if (_image == null) {
      _clear();
    } else {
      setState(_clear);
    }
  }

  bool _onScreen() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!_enabled ||
        lifecycle == AppLifecycleState.hidden ||
        lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.detached) {
      return false;
    }
    final scroll = _scroll;
    if (scroll == null) return _inWindow && context.size?.isEmpty == false;
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        !scroll.hasContentDimensions) {
      return false;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return false;
    final start = viewport.getOffsetToReveal(box, 0).offset - scroll.pixels;
    final extent = scroll.axis == Axis.horizontal
        ? box.size.width
        : box.size.height;
    return start < scroll.viewportDimension && start + extent > 0;
  }

  void _windowChanged() {
    // Only crossing a window edge affects this panel. Its own layout and
    // lifecycle changes still trigger checks, as do gestures over a retry.
    if (_inWindow != _visible) _check();
  }

  void _check() {
    // Drop queued and cancellable work immediately. A local read cannot be
    // stopped; let a reversal reuse it only while this same slot stays live.
    if (_visible && !_inWindow && _image == null && !_keepLocalRead) _suspend();
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted) return;
      final visible = _onScreen();
      if (visible && !_active) {
        _suspend();
        return;
      }
      if (visible && _failed) {
        if (!_visible) {
          _visible = true;
          _watchRetry();
          widget.transform?.addListener(_check);
        }
        _placeRetry();
        _report(false);
        return;
      }
      if (visible && _decoded) _report(true);
      if (visible &&
          _visible &&
          _image != null &&
          (widget.zoomable || widget.section.requests.readOnline != null)) {
        _adaptDecode();
        return;
      }
      if (visible == _visible &&
          (!visible ||
              _image != null ||
              _reading ||
              _settle != null ||
              widget.section.requests._waiting.contains(this))) {
        return;
      }
      _visible = visible;
      if (!visible) {
        if (!_keepLocalRead) _hide();
      } else if (!_failed && !_reading) {
        final requests = widget.section.requests;
        if (widget.section.reader == null && requests.readOnline != null) {
          // A fast fling should not occupy a worker lane with a timer or
          // block an already settled page waiting for its approved request.
          _settle = Timer(const Duration(milliseconds: 90), () {
            _settle = null;
            if (_eligible) requests._enqueue(this);
          });
        } else {
          requests._enqueue(this);
        }
      }
    });
  }

  // A larger viewport should not leave a portrait-sized decode on screen.
  // Debounce window drags and never resize in response to pinch, scroll, or
  // correcting the estimated height of an unknown panel.
  void _adaptDecode() {
    final size = context.size;
    final previous = _decodedFor;
    final image = _image;
    if (size == null || size.isEmpty || previous == null || image == null) {
      return;
    }
    final density = MediaQuery.devicePixelRatioOf(context);
    // A resize can reverse before the debounce expires. Never apply the
    // abandoned target to a page that has already returned to its old size.
    _settle?.cancel();
    _settle = null;
    if (previous.density == density &&
        previous.size.width == size.width &&
        (widget.strip ||
            !widget.zoomable ||
            previous.size.height == size.height)) {
      return;
    }
    _settle = Timer(const Duration(milliseconds: 180), () {
      _settle = null;
      if (!_eligible || !identical(_image, image)) return;
      final viewport = context.size;
      if (viewport == null || viewport.isEmpty) return;
      final ratio = MediaQuery.devicePixelRatioOf(context);
      _decodedFor = (size: viewport, density: ratio);
      final next = _decode(image.imageProvider, viewport, ratio);
      // A fit decode can be limited by a different edge after rotation.
      // Equal-area boxes need not offer equal detail for an unmeasured page.
      double pixels(ResizeImage target) {
        final aspect = _frameAspect;
        final width = target.width!.toDouble();
        final height = target.height!.toDouble();
        if (aspect == null) return width * height;
        final fitted = math.min(width, height * aspect);
        return fitted * fitted / aspect;
      }

      final before = pixels(image);
      final after = pixels(next);
      final larger =
          after > before * 1.65 && !widget.section.requests._lowMemory;
      if (!larger && after * 2 > before) return;
      setState(() {
        _frameFitsLowMemory = false;
        _image = next;
      });
      unawaited(image.evict());
    });
  }

  ResizeImage _decode(
    ImageProvider<Object> provider,
    Size viewport,
    double ratio,
  ) {
    // Only the decode target changes axes. Resize tracking uses the outer
    // viewport so a rotation preference alone never requests another decode.
    final split = widget.strip && widget.splitRightFirst != null;
    final turn = split ? null : widget.quarterTurn?.call();
    final size = split
        ? Size(viewport.width * 2, viewport.height / 2)
        : turn == 1 || turn == -1
        ? viewport.flipped
        : viewport;
    // Leave detail for zoom, without decoding again during the gesture.
    final lean = widget.section.requests._lowMemory;
    final density = !lean && widget.zoomable && ratio < 2 ? ratio * 1.5 : ratio;
    final edge = lean ? _lowMemoryEdge : _displayEdge;
    var width = (size.width * density).ceil().clamp(1, edge);
    var height = widget.onAspect != null && (widget.strip || !widget.zoomable)
        ? edge
        : (size.height * density).ceil().clamp(1, edge);
    // Once a panel's real proportions have been learned, its slot also
    // provides the fitted ratio when revisiting an unmeasured page.
    final item = widget.item;
    final aspect = _trimmed
        ? null
        : item.width > 0 && item.height > 0
        ? item.width / item.height
        : widget.strip && widget.onAspect == null && !size.isEmpty
        ? size.width / size.height
        : null;
    if (aspect != null) {
      width = math.min(width, (height * aspect).ceil());
      height = math.min(height, (width / aspect).ceil());
    }
    // Request a bounded box even when the source dimensions are inaccurate.
    final pixels = width * height;
    const maxPixels = 2 * 1024 * 1024;
    if (pixels > maxPixels) {
      final factor = math.sqrt(maxPixels / pixels);
      width = math.max(1, (width * factor).floor());
      height = math.max(1, (height * factor).floor());
    }
    return ResizeImage(
      provider,
      width: width,
      height: height,
      policy: ResizeImagePolicy.fit,
    );
  }

  Future<void> _read() async {
    _reading = true;
    final revision = _revision;
    final part = widget.section;
    final online = part.reader == null ? part.requests.readOnline : null;
    try {
      Uint8List? preview;
      if (widget.trim && !part.requests.trimUnsupported) {
        preview = await (part.reader as ChapterImagePreviewReader)
            .readTrimmedChapterImage(
              part.bookId,
              part.index,
              widget.item.sequence,
              part.images.revision,
            );
        if (!mounted || !_eligible || revision != _revision) return;
        // Only a null response means this host lacks the preview operation.
        // Keep the requested variant mounted while using the original bytes.
        if (preview == null && !part.requests.trimUnsupported) {
          part.requests._trimUnsupported = true;
          notify(context, context.l10n.readingFlowTrimUnavailable);
        }
      }
      final data =
          preview ??
          (online == null
              ? await part.reader?.readChapterImage(
                  part.bookId,
                  part.index,
                  widget.item.sequence,
                  part.images.revision,
                )
              : await online(
                  part.index,
                  widget.item.sequence,
                  part.images.revision,
                  () => _eligible && revision == _revision,
                  (cancel) {
                    if (_eligible && revision == _revision) {
                      _cancelPending = cancel;
                    } else {
                      unawaited(
                        Future<void>.sync(cancel).catchError((Object _) {}),
                      );
                    }
                  },
                ));
      if (!mounted || !_eligible || revision != _revision) return;
      if (data == null ||
          data.isEmpty ||
          (online == null &&
              preview == null &&
              data.length != widget.item.bytes)) {
        _fail();
        return;
      }
      final size = context.size!;
      final density = MediaQuery.devicePixelRatioOf(context);
      _trimmed = preview != null;
      final image = _decode(MemoryImage(data), size, density);
      setState(() {
        final height =
            !_trimmed && widget.item.width > 0 && widget.item.height > 0
            ? size.width * widget.item.height / widget.item.width
            : double.infinity;
        _fit = widget.strip && (size.height - height).abs() < .5
            ? BoxFit.fill
            : BoxFit.contain;
        _decodedFor = (size: size, density: density);
        _image = image;
      });
    } catch (_) {
      if (revision == _revision && _eligible) _fail();
    } finally {
      if (revision == _revision) {
        _reading = false;
        _cancelPending = null;
      }
    }
  }

  Widget _frame(BuildContext context, Widget child, int? frame, bool sync) {
    // Report the source ratio before any visual transform.
    if (frame != null && !_decoded && _visible && _enabled) {
      _decoded = true;
      if (widget.section.requests.onPageStatus != null) _check();
    }
    if (frame == 0 && _eligible && child is RawImage) {
      final image = child.image;
      if (image != null && image.width > 0 && image.height > 0) {
        _frameAspect ??= image.width / image.height;
        _frameFitsLowMemory =
            image.width <= _lowMemoryEdge && image.height <= _lowMemoryEdge;
        widget.onAspect?.call(widget.ordinal, image.height / image.width);
      }
    }
    // A gapless replacement can still paint its previous image before frame 0.
    if (child is! RawImage || child.image == null) return child;
    final filter = widget.filter;
    final rightFirst = widget.strip ? widget.splitRightFirst : null;
    if (rightFirst != null) {
      final panels = CustomPaint(
        size: Size.infinite,
        painter: _SplitStripPainter(
          child.image!,
          rightFirst,
          child.filterQuality,
        ),
      );
      return filter == null
          ? panels
          : ColorFiltered(colorFilter: filter, child: panels);
    }
    final artwork = filter == null
        ? child
        : ColorFiltered(colorFilter: filter, child: child);
    final turn = widget.quarterTurn?.call();
    if (turn == null || (turn != 1 && turn != -1)) return artwork;
    return RotatedBox(quarterTurns: turn, child: artwork);
  }

  void _report(bool ready) {
    if (_reported || !_eligible) return;
    _reported = true;
    final part = widget.section;
    part.requests.onPageStatus?.call(
      part.index,
      widget.item.sequence,
      part.images.revision,
      ready,
    );
  }

  void _fail() {
    if (_failed) return;
    _cancelPending = null;
    setState(() {
      _clear();
      _failed = true;
    });
    if (_visible) {
      _watchRetry();
      widget.transform?.addListener(_check);
    }
    _check();
  }

  Widget _decodeError(BuildContext context, ResizeImage failed) {
    // Image reports decode failures during build. Release just its provider
    // after the frame, even when the error belongs to an oversized panel.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(failed, _image)) _fail();
    });
    return _error(context);
  }

  void _watchRetry() {
    // Inline illustrations already listen to their surrounding viewport.
    final scroll = widget.visibleWindow == null
        ? null
        : Scrollable.maybeOf(context)?.position;
    if (_retryScroll == scroll) return;
    _retryScroll?.removeListener(_check);
    _retryScroll = scroll;
    scroll?.addListener(_check);
  }

  void _stopWatchingRetry() {
    _retryScroll?.removeListener(_check);
    _retryScroll = null;
    widget.transform?.removeListener(_check);
    _retryArea = null;
  }

  // The center of a tall strip or zoomed page may be many screens away.
  // Only failed pages need to track the visible rectangle of their action.
  void _placeRetry() {
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return;
    }
    var bounds = Offset.zero & MediaQuery.sizeOf(context);
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport case final RenderBox clip when clip.hasSize) {
      bounds = bounds.intersect(
        Rect.fromPoints(
          clip.localToGlobal(Offset.zero),
          clip.localToGlobal(clip.size.bottomRight(Offset.zero)),
        ),
      );
    }
    if (bounds.isEmpty) return;
    final area = (Offset.zero & box.size).intersect(
      Rect.fromPoints(
        box.globalToLocal(bounds.topLeft),
        box.globalToLocal(bounds.bottomRight),
      ),
    );
    if (area.isFinite && !area.isEmpty && area != _retryArea) {
      setState(() => _retryArea = area);
    }
  }

  void _retry() {
    // Both failed reads and failed decodes reach this button. A queued
    // activation must not cancel a retry or reload an off-screen page.
    if (!_eligible || !_canRetry || _reading || !_failed || !_onScreen()) {
      return;
    }
    _stopWatchingRetry();
    setState(() {
      _clear();
      _failed = false;
    });
    widget.section.requests._enqueue(this);
  }

  Widget _error(BuildContext context) => LayoutBuilder(
    builder: (context, box) =>
        box.maxHeight < Space.target * 2 || box.maxWidth < Space.target * 2
        ? Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _canRetry
                  ? _retryButton(context)
                  : Icon(
                      Icons.broken_image_outlined,
                      semanticLabel:
                          context.l10n.chapterIllustrationUnavailable,
                    ),
            ),
          )
        : Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  context.l10n.chapterIllustrationUnavailable,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_canRetry)
                _retryButton(
                  context,
                  expanded:
                      box.maxWidth >= Space.target * 5 &&
                      box.maxHeight >= Space.target * 3 &&
                      MediaQuery.textScalerOf(context).scale(14) <= 22,
                ),
            ],
          ),
  );

  bool get _canRetry =>
      widget.section.reader != null ||
      widget.section.requests.readOnline != null;

  Widget _retryButton(BuildContext context, {bool expanded = false}) {
    final revision = _revision;
    final label = context.l10n.readingFlowRetryImage(widget.ordinal + 1);
    void retry() {
      if (mounted && revision == _revision) _retry();
    }

    const icon = Icon(Icons.refresh_rounded);
    return ReaderTouchSurface.action(
      child: expanded
          ? TextButton.icon(onPressed: retry, icon: icon, label: Text(label))
          : IconButton(onPressed: retry, tooltip: label, icon: icon),
    );
  }

  @override
  Widget build(BuildContext context) {
    final alt = widget.item.alt;
    final image = _image;
    final area = _retryArea;
    return Semantics(
      container: true,
      image: true,
      label: alt == null || alt.isEmpty
          ? context.l10n.chapterIllustration(widget.ordinal + 1)
          : alt,
      child: _failed
          ? area == null
                ? _error(context)
                : Stack(
                    children: [
                      Positioned.fromRect(rect: area, child: _error(context)),
                    ],
                  )
          : image == null
          ? const Icon(Icons.image_outlined)
          : Image(
              image: image,
              gaplessPlayback:
                  widget.zoomable && !widget.section.requests._lowMemory,
              // A strip can turn without reloading. The old fill decision
              // only applied to the unrotated slot's exact aspect ratio.
              fit: widget.strip && widget.quarterTurn != null
                  ? BoxFit.contain
                  : _fit,
              alignment: widget.alignment,
              filterQuality: widget.section.requests._lowMemory
                  ? FilterQuality.low
                  : FilterQuality.medium,
              excludeFromSemantics: true,
              frameBuilder:
                  widget.filter == null &&
                      widget.quarterTurn == null &&
                      (!widget.strip || widget.splitRightFirst == null) &&
                      widget.onAspect == null &&
                      widget.section.requests.onPageStatus == null
                  ? null
                  : _frame,
              errorBuilder: (context, _, _) => _decodeError(context, image),
            ),
    );
  }
}

Widget originalIllustrationsNotice(
  BuildContext context, {
  required bool paged,
  required Widget content,
  required VoidCallback onOriginal,
}) {
  final prompt = Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        context.l10n.chapterIllustrationsOriginal,
        textAlign: TextAlign.center,
      ),
      ReaderTouchSurface.action(
        child: TextButton(
          onPressed: onOriginal,
          child: Text(context.l10n.showOriginal),
        ),
      ),
    ],
  );
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (paged)
        Flexible(child: SingleChildScrollView(child: prompt))
      else
        prompt,
      if (paged) Expanded(flex: 2, child: content) else content,
    ],
  );
}
