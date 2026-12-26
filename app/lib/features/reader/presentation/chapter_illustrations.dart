import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../library/domain/library.dart';
import 'reader_navigation.dart';

// A very narrow image must not stretch a section to millions of logical
// pixels. Keep its proportions inside a bounded box, even while retrying.
const _displayEdge = 2048;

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
    Alignment alignment = Alignment.center,
    ValueListenable<({int first, int last})>? visibleWindow,
    void Function(int page, double heightOverWidth)? onAspect,
  }) => _Illustration(this, ordinal, zoomable, onAspect, alignment, visibleWindow);

  Widget flow(ChapterBody content) {
    final children = <Widget>[];
    var start = 0;
    for (final (ordinal, item) in images.items.indexed) {
      final end = offsetOf(ordinal);
      if (end > start) {
        children.add(content.window(TextRange(start: start, end: end)));
      }
      children.add(
        ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: Space.target,
            maxHeight: _displayEdge.toDouble(),
          ),
          child: AspectRatio(
            aspectRatio: item.width > 0 && item.height > 0 ? item.width / item.height : .75,
            child: page(ordinal),
          ),
        ),
      );
      start = end;
    }
    if (start < content.text.length) {
      children.add(
        content.window(TextRange(start: start, end: content.text.length)),
      );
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
  ChapterImageRequests({this.readOnline});

  // Only for the online viewer. Its engine checks image sizes at fetch time.
  final Future<Uint8List> Function(
    int chapter,
    int page,
    String revision,
    bool Function() visible,
    void Function(Future<void> Function()) onCancel,
  )? readOnline;

  final _waiting = <_IllustrationState>{};
  int _active = 0;
  bool _lowMemory = false;

  void _enqueue(_IllustrationState slot) {
    _waiting.add(slot);
    _pump();
  }

  void _pump() {
    while (_active < (_lowMemory ? 1 : 2) && _waiting.isNotEmpty) {
      final next = _waiting.first;
      _waiting.remove(next);
      if (!next._eligible) continue;
      _active++;
      unawaited(
        next._read().whenComplete(() {
          _active--;
          _pump();
        }),
      );
    }
  }
}

class _Illustration extends StatefulWidget {
  _Illustration(this.section, this.ordinal, this.zoomable, this.onAspect,
      this.alignment, this.visibleWindow)
    : super(key: ValueKey((section, ordinal)));

  final ChapterIllustrations section;
  final int ordinal;
  final bool zoomable;
  final Alignment alignment;
  final ValueListenable<({int first, int last})>? visibleWindow;
  final void Function(int page, double heightOverWidth)? onAspect;
  ChapterImage get item => section.images.items[ordinal];

  @override
  State<_Illustration> createState() => _IllustrationState();
}

class _IllustrationState extends State<_Illustration>
    with WidgetsBindingObserver {
  ScrollPosition? _scroll;
  ResizeImage? _image;
  BoxFit _fit = BoxFit.contain;
  bool _queued = false, _visible = false, _failed = false, _enabled = false;
  bool _reading = false;
  int _revision = 0;
  Timer? _settle;
  Future<void> Function()? _cancelPending;

  bool get _inWindow {
    final window = widget.visibleWindow?.value;
    return window == null || widget.ordinal >= window.first && widget.ordinal <= window.last;
  }

  bool get _eligible => mounted && _visible && _enabled && _inWindow;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.visibleWindow?.addListener(_check);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = TickerMode.valuesOf(context).enabled;
    // The closest viewport can be a horizontal pager or a vertical strip.
    // A long strip computes one visible range from its known panel extents.
    // Do not walk the render tree per mounted page on every scroll tick.
    final position = widget.visibleWindow == null ? Scrollable.maybeOf(context)?.position : null;
    if (position != _scroll) {
      _scroll?.removeListener(_check);
      _scroll = position;
      _scroll?.addListener(_check);
    }
    _check();
  }

  @override
  void didUpdateWidget(_Illustration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visibleWindow != widget.visibleWindow) {
      oldWidget.visibleWindow?.removeListener(_check);
      widget.visibleWindow?.addListener(_check);
    }
    _check();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (_visible && state != AppLifecycleState.inactive) {
      _hide();
    }
  }

  @override
  void didHaveMemoryPressure() {
    widget.section.requests._lowMemory = true;
    if (!_eligible) {
      _hide();
      return;
    }
    final image = _image;
    if (image == null || (image.width ?? 0) <= 1024 && (image.height ?? 0) <= 1024) return;
    // Release the large decode without another file read or network request.
    // Reuse the same compressed bytes for the reduced visible image.
    unawaited(image.evict());
    setState(() {
      _image = ResizeImage(
        image.imageProvider,
        width: math.min(image.width ?? 1024, 1024),
        height: math.min(image.height ?? 1024, 1024),
        policy: ResizeImagePolicy.fit,
      );
    });
  }

  @override
  void dispose() {
    _clear();
    widget.visibleWindow?.removeListener(_check);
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
    if (cancel != null) unawaited(Future<void>.sync(cancel).catchError((Object _) {}));
    widget.section.requests._waiting.remove(this);
    final image = _image;
    if (image != null) unawaited(image.evict());
    _image = null;
  }

  void _hide() {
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
    if (scroll == null) return _inWindow;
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
    final extent =
        scroll.axis == Axis.horizontal ? box.size.width : box.size.height;
    return start < scroll.viewportDimension && start + extent > 0;
  }

  void _check() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted) return;
      final visible = _onScreen();
      if (visible == _visible &&
          (!visible || _image != null || _reading || _settle != null ||
              widget.section.requests._waiting.contains(this))) return;
      _visible = visible;
      if (!visible) {
        _hide();
      } else if (!_failed) {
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

  Future<void> _read() async {
    _reading = true;
    final revision = _revision;
    final part = widget.section;
    final online = part.reader == null ? part.requests.readOnline : null;
    try {
      final data = online == null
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
                  unawaited(Future<void>.sync(cancel).catchError((Object _) {}));
                }
              },
            );
      if (!_eligible || revision != _revision) return;
      if (data == null || data.isEmpty ||
          (online == null && data.length != widget.item.bytes)) {
        setState(() => _failed = true);
        return;
      }
      // Leave some detail for a double tap without decoding again during zoom.
      final ratio = MediaQuery.devicePixelRatioOf(context);
      final lean = part.requests._lowMemory;
      final density = !lean && widget.zoomable && ratio < 2 ? ratio * 1.5 : ratio;
      final size = context.size!;
      final edge = lean ? 1024 : _displayEdge;
      var decodeWidth = (size.width * density).ceil().clamp(1, edge);
      var decodeHeight = widget.onAspect != null &&
              (widget.visibleWindow != null || !widget.zoomable)
          ? edge : (size.height * density).ceil().clamp(1, edge);
      // Respect the longer-edge limit while avoiding a 16 MiB square
      // allocation for each side of a tablet spread. Count fitted pixels,
      // so narrow panels keep their original detail.
      final item = widget.item;
      final aspect = item.width > 0 && item.height > 0 ? item.width / item.height : null;
      if (aspect != null) {
        decodeWidth = math.min(decodeWidth, (decodeHeight * aspect).ceil());
        decodeHeight = math.min(decodeHeight, (decodeWidth / aspect).ceil());
      }
      // The page dimensions can be a source hint. Bound the requested box
      // itself even if the decoder sees different intrinsic proportions.
      final pixels = decodeWidth * decodeHeight;
      const maxPixels = 2 * 1024 * 1024;
      if (pixels > maxPixels) {
        final factor = math.sqrt(maxPixels / pixels);
        decodeWidth = math.max(1, (decodeWidth * factor).floor());
        decodeHeight = math.max(1, (decodeHeight * factor).floor());
      }
      setState(() {
        // The strip already occupies the exact aspect ratio. Fill the last
        // fractional pixel even when the decoder rounded a dimension. Extreme
        // ratios that reached a layout cap still keep their proportions.
        final height = widget.item.width > 0 && widget.item.height > 0
            ? size.width * widget.item.height / widget.item.width
            : double.infinity;
        _fit = widget.zoomable &&
                widget.visibleWindow != null &&
                (size.height - height).abs() < .5
            ? BoxFit.fill
            : BoxFit.contain;
        _image = ResizeImage(
          MemoryImage(data),
          width: decodeWidth,
          // A temporary portrait slot must not limit the detail in a tall
          // panel. The same single decode still fits within both edge caps.
          height: decodeHeight,
          policy: ResizeImagePolicy.fit,
        );
      });
    } catch (_) {
      if (_eligible && revision == _revision) setState(() => _failed = true);
    } finally {
      if (revision == _revision) {
        _reading = false;
        _cancelPending = null;
      }
    }
  }

  Widget _frame(BuildContext context, Widget child, int? frame, bool sync) {
    // Image owns the frame and its lifetime. Only copy the ratio, without
    // resolving the provider again or holding on to any image handles.
    if (frame == 0 && _visible && _enabled && child is RawImage) {
      final image = child.image;
      if (image != null && image.width > 0 && image.height > 0) {
        widget.onAspect?.call(widget.ordinal, image.height / image.width);
      }
    }
    return child;
  }

  void _retry() {
    if (!_visible) return;
    setState(() {
      _clear();
      _failed = false;
    });
    widget.section.requests._enqueue(this);
  }

  Widget _error(BuildContext context) => LayoutBuilder(
    builder: (context, box) => box.maxHeight < Space.target
        ? FittedBox(
            fit: BoxFit.scaleDown,
            child: _retryButton(context),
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
              if (_canRetry) _retryButton(context),
            ],
          ),
  );

  bool get _canRetry =>
      widget.section.reader != null || widget.section.requests.readOnline != null;

  Widget _retryButton(BuildContext context) => ReaderTouchSurface.action(
    child: IconButton(
      onPressed: _canRetry ? _retry : null,
      tooltip: context.l10n.retry,
      icon: const Icon(Icons.refresh_rounded),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final alt = widget.item.alt;
    return Semantics(
      container: true,
      image: true,
      label: alt == null || alt.isEmpty
          ? context.l10n.chapterIllustration(widget.ordinal + 1)
          : alt,
      child: _failed
          ? _error(context)
          : _image == null
          ? const Icon(Icons.image_outlined)
          : Image(
              image: _image!,
              fit: _fit,
              alignment: widget.alignment,
              filterQuality: widget.section.requests._lowMemory
                  ? FilterQuality.low : FilterQuality.medium,
              excludeFromSemantics: true,
              frameBuilder: widget.onAspect == null ? null : _frame,
              errorBuilder: (context, _, _) => _error(context),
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
