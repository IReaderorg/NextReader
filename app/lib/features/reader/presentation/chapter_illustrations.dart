import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show Image;

import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/controls.dart' show notify;
import 'package:omnira/design/mira.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../library/domain/library.dart';
import '../../sources/domain/source.dart' show SourceFailure, SourceIssue;
import 'reader_lifecycle.dart';
import 'reader_navigation.dart';

// A very narrow image must not stretch a section to millions of logical
// pixels. Keep its proportions inside a bounded box, even while retrying.
const _displayEdge = 2048;
const _lowMemoryEdge = 1024;
const _stripDisplayEdge = 16384;
const _stripLowMemoryEdge = 8192;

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
    int preloadAhead = 0,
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
    preloadAhead.clamp(0, 3),
    priorityPage,
    transform,
    filter,
    trim &&
        (reader is ChapterImagePreviewReader ||
            (reader == null && requests.readTrimmedOnline != null)),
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

typedef _ImageKey = ({
  ObjectKey owner,
  int book,
  int chapter,
  int sequence,
  String revision,
  bool trim,
  bool offline,
  bool inline,
});
typedef _PageBytes = ({Uint8List bytes, bool trimmed});

// A request belongs to a page, not to the first slot that mounted it.
final class _ImageRead {
  _ImageRead(this.key, {required this.online});

  final _ImageKey key;
  final bool online;
  final slots = <_IllustrationState>{};
  Future<void> Function()? _cancel;
  bool cancelled = false;

  bool get current =>
      !cancelled && slots.any((slot) => slot._wanted && slot._readKey == key);

  void attach(_IllustrationState slot) {
    slots.add(slot);
    slot._job = this;
  }

  void detach(_IllustrationState slot) {
    slots.remove(slot);
    if (!online || slots.isNotEmpty) return;
    // A replacement slot can join in the same frame. Do not leave an
    // abandoned online request running through the next scroll event.
    scheduleMicrotask(() {
      if (slots.isEmpty) _abort();
    });
  }

  void onCancel(Future<void> Function() cancel) {
    _cancel = cancel;
    if (!current) _abort();
  }

  void _abort() {
    cancelled = true;
    final cancel = _cancel;
    _cancel = null;
    if (cancel != null) {
      unawaited(Future<void>.sync(cancel).catchError((Object _) {}));
    }
  }
}

typedef ChapterImageOnlineRead = Future<Uint8List> Function(
  int chapter,
  int page,
  String revision,
  bool Function() visible,
  void Function(Future<void> Function()) onCancel,
);

/// Two read lanes across the reader, at most one of them speculative.
/// Only mounted pages in the shared window can request lookahead.
final class ChapterImageRequests {
  ChapterImageRequests({
    this.readOnline,
    this.readTrimmedOnline,
    this.onPageStatus,
    this.offlineOnly,
    this.loadOnline,
  });

  // Only for the online viewer. Its engine checks image sizes at fetch time.
  final ChapterImageOnlineRead? readOnline;
  final ChapterImageOnlineRead? readTrimmedOnline;
  final void Function(int chapter, int page, String revision, bool ready)?
  onPageStatus;
  final bool Function()? offlineOnly;
  final VoidCallback? loadOnline;

  ChapterImageOnlineRead? _online(bool trim) =>
      trim ? readTrimmedOnline : readOnline;

  final _waiting = <_IllustrationState>{};
  final _active = <_ImageKey, _ImageRead>{};
  final _ready = <_ImageKey, _PageBytes>{};
  static const _byteBudget = 4 * 1024 * 1024;
  int _mounted = 0;
  bool _scheduled = false;
  bool _lowMemory = false;
  bool get lowMemory => _lowMemory;
  bool _trimUnsupported = false;
  bool get trimUnsupported => _trimUnsupported;

  void trimMemory() {
    if (_lowMemory) return;
    _lowMemory = true;
    _ready.clear();
    _waiting.removeWhere((slot) => !slot._eligible);
    for (final job in _active.values.toList(growable: false)) {
      if (job.online && !job.current) job._abort();
    }
  }

  void _remember(_ImageKey key, _PageBytes data) {
    // Count backing buffers, including a view into a larger allocation.
    if (_lowMemory ||
        key.inline ||
        data.bytes.buffer.lengthInBytes > _byteBudget) {
      return;
    }
    _ready.remove(key);
    _ready[key] = data;
    var bytes = _ready.values.fold<int>(
      0,
      (total, page) => total + page.bytes.buffer.lengthInBytes,
    );
    while (_ready.length > 4 || bytes > _byteBudget) {
      bytes -= _ready.remove(_ready.keys.first)!.bytes.buffer.lengthInBytes;
    }
  }

  bool _reuse(_IllustrationState slot) {
    final key = slot._readKey;
    final cached = _ready[key];
    if (cached != null) {
      if (slot._eligible) slot._show(cached);
      return true;
    }
    final job = _active[key];
    if (job == null || job.cancelled) return false;
    job.attach(slot);
    return true;
  }

  void _enqueue(_IllustrationState slot) {
    if (!slot._wanted || _reuse(slot)) return;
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
    _IllustrationState? visible;
    _IllustrationState? ahead;
    for (final slot in _waiting) {
      if (!slot._wanted) return slot;
      if (_active.containsKey(slot._readKey)) continue;
      if (slot._inWindow) {
        if (slot._priority) return slot;
        visible ??= slot;
      } else if (ahead == null || slot._distanceAhead < ahead._distanceAhead) {
        ahead = slot;
      }
    }
    if (visible != null) return visible;
    if (_active.values.any((job) => !job.slots.any((s) => s._eligible))) {
      return null;
    }
    return ahead;
  }

  void _pump() {
    _scheduled = false;
    while (_active.length < _limit && _waiting.isNotEmpty) {
      final next = _next();
      if (next == null) return;
      _waiting.remove(next);
      if (!next._wanted || _reuse(next)) continue;
      final key = next._readKey;
      final reader = next.widget.section.reader;
      final job = _ImageRead(key, online: reader == null)..attach(next);
      _active[key] = job;
      _waiting.removeWhere((slot) {
        if (!slot._wanted) return true;
        if (slot._readKey != key) return false;
        job.attach(slot);
        return true;
      });
      unawaited(_read(job, reader));
    }
  }

  Future<void> _read(_ImageRead job, ChapterImageReader? reader) async {
    final key = job.key;
    final online = reader == null ? _online(key.trim) : null;
    _PageBytes? result;
    bool offlineMissing = false;
    bool retryable = false;
    try {
      Uint8List? preview;
      if (key.trim && reader != null) {
        preview = await (reader as ChapterImagePreviewReader)
            .readTrimmedChapterImage(
              key.book,
              key.chapter,
              key.sequence,
              key.revision,
            );
        if (!job.current) return;
        if (preview == null) {
          if (!_trimUnsupported) {
            _trimUnsupported = true;
            for (final slot in job.slots) {
              if (slot._eligible) {
                slot._trimUnavailable();
                break;
              }
            }
          }
          // Rejoin an existing original read rather than fetch twice.
          return;
        }
      }
      final data =
          preview ??
          (online == null
              ? await reader?.readChapterImage(
                  key.book,
                  key.chapter,
                  key.sequence,
                  key.revision,
                )
              : await online(
                  key.chapter,
                  key.sequence,
                  key.revision,
                  () => job.current,
                  job.onCancel,
                ));
      if (job.current && data != null && data.isNotEmpty) {
        result = (bytes: data, trimmed: key.trim);
        _remember(key, result);
      }
    } on SourceFailure catch (error) {
      offlineMissing =
          key.offline &&
          (error.issue == SourceIssue.contentUnavailable ||
              error.issue == SourceIssue.unavailable);
      retryable =
          job.online &&
          !offlineMissing &&
          switch (error.issue) {
            SourceIssue.network ||
            SourceIssue.timeout ||
            SourceIssue.rateLimited ||
            SourceIssue.unavailable ||
            SourceIssue.contentUnavailable => true,
            _ => false,
          };
    } catch (_) {
      retryable = job.online && !key.offline;
      // The page shows a localized retry without retaining private details.
    } finally {
      job._cancel = null;
      _active.remove(key);
      for (final slot in job.slots) {
        slot._job = null;
        if (!slot._wanted) continue;
        if (job.cancelled || key != slot._readKey) {
          _enqueue(slot);
        } else if (slot._eligible) {
          if (result == null) {
            slot._fail(offlineMissing: offlineMissing, retryable: retryable);
          } else {
            slot._show(result);
          }
        }
      }
      job.slots.clear();
      _schedule();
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
    this.preloadAhead,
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
  final int preloadAhead;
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
  static const _retryDelays = [
    Duration(milliseconds: 800),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  ScrollPosition? _scroll;
  ModalRoute<dynamic>? _route;
  ScrollPosition? _retryScroll;
  Rect? _retryArea;
  Timer? _retryTimer;
  int _autoRetries = 0;
  bool _decoded = false, _reported = false;
  bool _trimmed = false;
  ResizeImage? _image;
  ({Size size, double density})? _decodedFor;
  double? _frameAspect;
  bool _aspectReported = false;
  bool _frameFitsLowMemory = false;
  BoxFit _fit = BoxFit.contain;
  bool _queued = false, _visible = false, _failed = false, _enabled = false;
  bool _prefetching = false, _offlineMissing = false;
  _ImageRead? _job;
  bool get _reading => _job != null;
  int _revision = 0;
  Timer? _settle;

  _ImageKey get _readKey {
    final part = widget.section;
    return (
      owner: ObjectKey(part.reader ?? part.requests),
      book: part.bookId,
      chapter: part.index,
      sequence: widget.item.sequence,
      revision: part.images.revision,
      trim:
          widget.trim &&
          (part.reader == null || !part.requests.trimUnsupported),
      offline: part.reader == null && part.requests.offlineOnly?.call() == true,
      inline: widget.visibleWindow == null,
    );
  }

  bool get _priority =>
      widget.priorityPage == null || widget.priorityPage!() == widget.ordinal;

  bool get _inWindow {
    final window = widget.visibleWindow?.value;
    return window == null ||
        widget.ordinal >= window.first && widget.ordinal <= window.last;
  }

  int get _distanceAhead => widget.ordinal - widget.visibleWindow!.value.last;

  bool get _ahead {
    final window = widget.visibleWindow?.value;
    if (window == null ||
        window.first > window.last ||
        widget.section.requests.lowMemory ||
        widget.item.bytes > ChapterImageRequests._byteBudget) {
      return false;
    }
    // Logical page numbers increase in both LTR and RTL layouts.
    return _distanceAhead >= 1 && _distanceAhead <= widget.preloadAhead;
  }

  bool get _active => _route?.isCurrent != false && readerInForeground;
  bool get _eligible => mounted && _visible && _enabled && _inWindow && _active;
  bool get _wanted =>
      mounted &&
      _enabled &&
      _active &&
      (widget.visibleWindow == null ? _visible : _inWindow || _ahead);

  @override
  void initState() {
    super.initState();
    widget.section.requests._mounted++;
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
    if (isReaderForegroundState(state)) {
      _check();
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (state == AppLifecycleState.inactive) {
      _suspend();
    } else {
      widget.section.requests._ready.clear();
      _hide();
    }
  }

  // A transient sheet may still show the underlying page. Keep its frame,
  // but stop queued work and reject late requests until the route returns.
  void _suspend() {
    if (!_active) {
      widget.section.requests._ready.clear();
    } else if (!_enabled) {
      widget.section.requests._ready.remove(_readKey);
    }
    if (!_enabled || !_active) {
      _prefetching = false;
    }
    if (_image == null) {
      if (_reading ||
          _settle != null ||
          _retryTimer != null ||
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
    final maxHeight = _verticalStrip ? _stripLowMemoryEdge : _lowMemoryEdge;
    if (image == null ||
        _frameFitsLowMemory ||
        (image.width ?? 0) <= _lowMemoryEdge &&
            (image.height ?? 0) <= maxHeight) {
      return;
    }
    // Release the large decode without another file read or network request.
    // Reuse the same compressed bytes for the reduced visible image.
    unawaited(image.evict());
    setState(() {
      _image = ResizeImage(
        image.imageProvider,
        width: math.min(image.width ?? _lowMemoryEdge, _lowMemoryEdge),
        height: math.min(image.height ?? maxHeight, maxHeight),
        policy: ResizeImagePolicy.fit,
      );
    });
  }

  @override
  void dispose() {
    _stopWatchingRetry();
    _clear();
    final requests = widget.section.requests;
    requests._mounted--;
    if (requests._mounted == 0) requests._ready.clear();
    widget.visibleWindow?.removeListener(_windowChanged);
    _scroll?.removeListener(_check);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _clear() {
    _revision++;
    _job?.detach(this);
    _job = null;
    _settle?.cancel();
    _settle = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    widget.section.requests._waiting.remove(this);
    final image = _image;
    if (image != null) unawaited(image.evict());
    _image = null;
    _decodedFor = null;
    _frameAspect = null;
    _aspectReported = false;
    _frameFitsLowMemory = false;
    _trimmed = false;
    _decoded = _reported = false;
  }

  void _hide() {
    // A kept-alive page still observes the shared window. Release its
    // per-gesture listeners and re-place the guarded button on re-entry.
    if (_failed && _visible) _stopWatchingRetry();
    _visible = false;
    _prefetching = false;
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
    if (_inWindow != _visible || _ahead != _prefetching) _check();
  }

  void _check() {
    // Invalidate the approval callback as soon as a seek leaves the range.
    if (!_inWindow && !_ahead && _image == null) _suspend();
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted) return;
      if (!_enabled || !_active) {
        _suspend();
        return;
      }
      if (!_onScreen()) {
        if (!_ahead) {
          if (_visible || _prefetching || _reading) _hide();
          return;
        }
        if (_prefetching) return;
        // Keep only compressed bytes ahead of the viewport. Never lay out
        // an unseen frame, report progress or display an error for it.
        final hadFrame = _image != null;
        if (_visible && _failed) _stopWatchingRetry();
        _visible = false;
        _prefetching = true;
        if (hadFrame) {
          setState(_clear);
        } else if (!_failed) {
          _request();
        }
        return;
      }
      if (_prefetching) {
        _prefetching = false;
        _settle?.cancel();
        _settle = null;
      }
      final entering = !_visible;
      _visible = true;
      if (_failed) {
        if (entering) {
          _watchRetry();
          widget.transform?.addListener(_check);
        }
        _placeRetry();
        _report(false);
        return;
      }
      if (_decoded) _report(true);
      if (_image != null) {
        if (widget.zoomable ||
            widget.section.requests._online(widget.trim) != null) {
          _adaptDecode();
        }
        return;
      }
      _request();
    });
  }

  void _request() {
    final requests = widget.section.requests;
    if (_reading ||
        _settle != null ||
        _retryTimer != null ||
        requests._waiting.contains(this)) {
      requests._schedule();
      return;
    }
    if (requests._reuse(this)) return;
    if (_prefetching ||
        widget.section.reader == null &&
            requests._online(widget.trim) != null) {
      // Give a settled screen first use of both lanes. Speculative reads
      // wait longer so a fling does not fetch each intervening page.
      final delay = _prefetching ? 180 : (_priority ? 70 : 90);
      _settle = Timer(Duration(milliseconds: delay), () {
        _settle = null;
        if (mounted) requests._enqueue(this);
      });
    } else {
      requests._enqueue(this);
    }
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

  bool get _verticalStrip {
    if (!widget.strip || widget.splitRightFirst != null) return false;
    final turn = widget.quarterTurn?.call();
    return turn != 1 && turn != -1;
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
    final verticalStrip = widget.strip && !split && turn != 1 && turn != -1;
    final size = split
        ? Size(viewport.width * 2, viewport.height / 2)
        : turn == 1 || turn == -1
        ? viewport.flipped
        : viewport;
    // Leave detail for zoom, without decoding again during the gesture.
    final lean = widget.section.requests._lowMemory;
    final density = !lean && widget.zoomable && ratio < 2 ? ratio * 1.5 : ratio;
    final edge = lean ? _lowMemoryEdge : _displayEdge;
    final stripHeight = lean ? _stripLowMemoryEdge : _stripDisplayEdge;
    var width = (size.width * density).ceil().clamp(1, edge);
    var height = verticalStrip
        ? stripHeight
        : widget.onAspect != null && !widget.zoomable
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
    if (verticalStrip) {
      // Tall webtoon strips are width-fitted and already bounded by the engine
      // (<= 16 MP, <= 16,384px tall). Cap area only when the real aspect ratio
      // is known so an unmeasured strip's height ceiling never crushes width.
      if (aspect != null) {
        final maxStripPixels = lean ? 4 * 1024 * 1024 : 16 * 1024 * 1024;
        final pixels = width * height;
        if (pixels > maxStripPixels) {
          final factor = math.sqrt(maxStripPixels / pixels);
          width = math.max(1, (width * factor).floor());
          height = math.max(1, (height * factor).floor());
        }
      }
    } else {
      // Request a bounded box even when the source dimensions are inaccurate.
      final pixels = width * height;
      final window = widget.visibleWindow?.value;
      final panels = window == null
          ? 1
          : math.max(1, window.last - window.first + 1);
      final maxPixels = math.min(
        2 * 1024 * 1024,
        (lean ? 1024 * 1024 : 4 * 1024 * 1024) ~/ panels,
      );
      if (pixels > maxPixels) {
        final factor = math.sqrt(maxPixels / pixels);
        width = math.max(1, (width * factor).floor());
        height = math.max(1, (height * factor).floor());
      }
    }
    return ResizeImage(
      provider,
      width: width,
      height: height,
      policy: ResizeImagePolicy.fit,
    );
  }

  void _trimUnavailable() {
    notify(context, context.l10n.readingFlowTrimUnavailable);
  }

  void _show(_PageBytes data) {
    if (!_eligible) return;
    _autoRetries = 0;
    if (widget.section.reader != null &&
        !data.trimmed &&
        data.bytes.length != widget.item.bytes) {
      _fail();
      return;
    }
    final size = context.size;
    if (size == null || size.isEmpty) return;
    final density = MediaQuery.devicePixelRatioOf(context);
    _trimmed = data.trimmed;
    final image = _decode(MemoryImage(data.bytes), size, density);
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
  }

  Widget _waitingPage() {
    const icon = Icon(Icons.image_outlined);
    // Inline illustrations keep their small glyph. The gallery also mounts
    // neighboring pages, so never start a separate animation in each slot.
    if (widget.visibleWindow == null) return icon;
    return LayoutBuilder(
      builder: (context, box) {
        if (box.biggest.shortestSide < Space.target * 2 ||
            ReadingScope.maybeOf(context)?.showMira == false) {
          return icon;
        }
        return const Center(
          child: Mira(pose: MiraPose.loading, size: 76, animate: false),
        );
      },
    );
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
        final aspect = _frameAspect ??= image.width / image.height;
        _frameFitsLowMemory =
            image.width <= _lowMemoryEdge &&
            image.height <=
                (_verticalStrip ? _stripLowMemoryEdge : _lowMemoryEdge);
        if (!_aspectReported && widget.onAspect != null) {
          _aspectReported = true;
          widget.onAspect!(widget.ordinal, 1 / aspect);
        }
      }
    }
    // A gapless replacement can still paint its previous image before frame 0.
    if (child is! RawImage) return child;
    if (child.image == null) {
      return widget.visibleWindow == null ? child : _waitingPage();
    }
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

  void _fail({bool offlineMissing = false, bool retryable = false}) {
    if (_failed) return;
    widget.section.requests._ready.remove(_readKey);
    if (retryable &&
        !offlineMissing &&
        _eligible &&
        _canRetry &&
        _autoRetries < _retryDelays.length) {
      final delay = _retryDelays[_autoRetries];
      _autoRetries++;
      _clear();
      final revision = _revision;
      _retryTimer = Timer(delay, () {
        _retryTimer = null;
        if (mounted &&
            revision == _revision &&
            _eligible &&
            !_failed &&
            _image == null) {
          widget.section.requests._enqueue(this);
        }
      });
      return;
    }
    setState(() {
      _clear();
      _failed = true;
      _offlineMissing = offlineMissing;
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
      if (!mounted || !identical(failed, _image)) return;
      final currentHeight = failed.height ?? 0;
      if (_verticalStrip && currentHeight > _displayEdge) {
        final fallbackHeight = currentHeight > _stripLowMemoryEdge
            ? _stripLowMemoryEdge
            : _displayEdge;
        unawaited(failed.evict());
        setState(() {
          _image = ResizeImage(
            failed.imageProvider,
            width: failed.width,
            height: fallbackHeight,
            policy: ResizeImagePolicy.fit,
          );
        });
        return;
      }
      _fail();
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
    _autoRetries = 0;
    setState(() {
      _clear();
      _failed = false;
      _offlineMissing = false;
    });
    widget.section.requests._enqueue(this);
  }

  Widget _error(BuildContext context) {
    final labels = context.l10n;
    final message = _offlineMissing
        ? labels.imageReaderOfflineGap
        : labels.chapterIllustrationUnavailable;
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxHeight < Space.target * 2 ||
            box.maxWidth < Space.target * 2) {
          return Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _canRetry
                  ? Semantics(label: message, child: _retryButton(context))
                  : Icon(Icons.broken_image_outlined, semanticLabel: message),
            ),
          );
        }
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_offlineMissing && box.maxHeight >= Space.target * 3)
              Flexible(
                child: Text(
                  labels.chapterIllustration(widget.ordinal + 1),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            Flexible(
              child: Text(
                message,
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
        );
      },
    );
  }

  bool get _canRetry =>
      widget.section.reader != null ||
      widget.section.requests._online(widget.trim) != null;

  Widget _retryButton(BuildContext context, {bool expanded = false}) {
    final revision = _revision;
    final load = _offlineMissing ? widget.section.requests.loadOnline : null;
    final label = load == null
        ? context.l10n.readingFlowRetryImage(widget.ordinal + 1)
        : context.l10n.imageReaderLoadOnline;
    void retry() {
      if (!mounted || revision != _revision) return;
      if (load != null) {
        load();
      } else {
        _retry();
      }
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
          ? _waitingPage()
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
