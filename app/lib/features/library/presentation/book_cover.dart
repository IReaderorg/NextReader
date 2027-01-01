import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/rendering.dart'
    show
        MatrixUtils,
        RenderAbstractViewport,
        RenderOffstage,
        RenderSliver,
        RenderSliverMultiBoxAdaptor;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/motion_policy.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../security/presentation/covered_art.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';

/// Share local artwork reads between visible copies (resume, row, detail
/// and backdrop). Remote source artwork keeps its own permission-aware loader.
/// The byte window belongs to a single mounted route, never to the process.
class BookCoverWindow extends StatefulWidget {
  const BookCoverWindow({
    super.key,
    required this.child,
    required this.revision,
    required this.settings,
  });

  final Widget child;
  final Object revision;
  final ReadingPreferences settings;

  @override
  State<BookCoverWindow> createState() => _BookCoverWindowState();
}

typedef _CoverKey = ({
  LibraryRepository library,
  int id,
  Object? fetchedAt,
  Object? updated,
  int? generation,
});

enum _CoverReach { hidden, nearby, visible }

final class _CoverRead {
  _CoverRead(this.key);
  final _CoverKey key;
  final viewers = <BuildContext>{};
  final result = Completer<Uint8List?>();

  // A list can reuse a mounted element for a different book during a fling.
  bool _matches(BuildContext view) {
    if (!view.mounted) return false;
    final tile = view.widget;
    return tile is BookCover &&
        tile.library == key.library &&
        tile.book.id == key.id &&
        tile.book.hasCover &&
        tile.book.fetchedAt == key.fetchedAt &&
        tile.book.lastUpdated == key.updated;
  }

  bool get needed => viewers.any(_matches);

  // A tile can intersect its grid while the whole tab is outside the pager.
  // A visible duplicate (such as Resume) still wins the shared read.
  _CoverReach get reach {
    var best = _CoverReach.hidden;
    for (final view in viewers) {
      if (!_matches(view)) continue;
      final render = view.findRenderObject();
      if (render == null || !render.attached) continue;
      var first = true;
      var reach = _CoverReach.visible;
      for (var node = render.parent; node != null; node = node.parent) {
        if (node is RenderOffstage && node.offstage) {
          reach = _CoverReach.hidden;
          break;
        }
        if (node is! RenderAbstractViewport) continue;
        final bounds = MatrixUtils.transformRect(
          render.getTransformTo(node),
          render.paintBounds,
        );
        if (!bounds.overlaps(node.paintBounds)) {
          reach = first ? _CoverReach.nearby : _CoverReach.hidden;
          if (!first) break;
        }
        first = false;
      }
      if (reach == _CoverReach.visible) return reach;
      if (reach == _CoverReach.nearby) best = reach;
    }
    return best;
  }
}

class _BookCoverWindowState extends State<BookCoverWindow>
    with WidgetsBindingObserver {
  static const _budget = 16 * 1024 * 1024;
  static const _maxEntries = 160;
  final _pending = <_CoverKey, _CoverRead>{};
  final _waiting = Queue<_CoverRead>();
  final _recent = <_CoverKey, Uint8List>{};
  ReadingPreferences get settings => widget.settings;
  int _bytes = 0;
  int _reading = 0;
  int _ready = 0;
  bool _scheduled = false;
  Duration? _orderedAt;
  int _generation = 0;
  bool _trimmed = false;
  bool _visible = false;
  late bool _foreground;
  late bool _incognito;
  late ThumbnailQuality _quality;
  ({
    SecurityController? owner,
    int? session,
    int? artwork,
    bool hidden,
    bool sealed,
  })?
  _session;

  bool get _active {
    final session = _session;
    final owner = session?.owner;
    return _foreground &&
        _visible &&
        session?.sealed != true &&
        owner?.sealed != true &&
        owner?.coverSession == session?.session &&
        owner?.artRevision == session?.artwork;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _incognito = widget.settings.incognito;
    _quality = widget.settings.effectiveThumbnailQuality;
    widget.settings.addListener(_settingsChanged);
  }

  void _settingsChanged() {
    final quality = widget.settings.effectiveThumbnailQuality;
    final private = widget.settings.incognito;
    if (_incognito == private && _quality == quality) return;
    setState(() {
      _quality = quality;
      _incognito = private;
      // The display copy can be smaller than the stored artwork. A quality
      // change must not reuse bytes prepared for a lower resolution.
      _invalidate();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final next = (
      owner: security,
      session: security?.coverSession,
      artwork: security?.artRevision,
      hidden: security?.hideArtwork == true,
      sealed: security?.sealed == true,
    );
    if (_session != next) _invalidate();
    _session = next;
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (_active) _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_active) _schedule();
  }

  @override
  void didUpdateWidget(BookCoverWindow old) {
    super.didUpdateWidget(old);
    if (old.settings != widget.settings) {
      old.settings.removeListener(_settingsChanged);
      _incognito = widget.settings.incognito;
      _quality = widget.settings.effectiveThumbnailQuality;
      widget.settings.addListener(_settingsChanged);
      _invalidate();
    } else if (old.revision != widget.revision) {
      _invalidate();
    } else if (_active) {
      _schedule();
    }
  }

  void _invalidate() {
    _generation++;
    for (final item in _waiting) {
      item.result.complete();
    }
    _waiting.clear();
    _ready = 0;
    _trimmed = false;
    _pending.clear();
    _releaseBytes();
  }

  @override
  void didHaveMemoryPressure() {
    // Keep this revision visible-only. Refilling the byte cache from the
    // backlog would immediately undo the memory-pressure notification.
    final notifyHidden = !_trimmed && !_visible;
    _trimmed = true;
    _releaseBytes();
    if (notifyHidden) setState(() {});
    _schedule();
  }

  void _releaseBytes() {
    // Keep serving mounted tiles, but release all retained byte buffers.
    _recent.clear();
    _bytes = 0;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.settings.removeListener(_settingsChanged);
    _invalidate();
    super.dispose();
  }

  Uint8List? peek(_CoverKey key) {
    if (!mounted ||
        !_active ||
        key.generation != _generation ||
        _session?.sealed == true) {
      return null;
    }
    final bytes = _recent.remove(key);
    if (bytes == null) return null;
    _recent[key] = bytes;
    return bytes;
  }

  Future<Uint8List?> read(BuildContext viewer, _CoverKey key) {
    if (!mounted || key.generation != _generation || _session?.sealed == true) {
      return SynchronousFuture<Uint8List?>(null);
    }
    final bytes = _active ? _recent.remove(key) : null;
    if (bytes != null) {
      _recent[key] = bytes;
      return SynchronousFuture<Uint8List?>(bytes);
    }
    final existing = _pending[key];
    if (existing != null) {
      existing.viewers.removeWhere((view) => !existing._matches(view));
      existing.viewers.add(viewer);
      _schedule();
      return existing.result.future;
    }
    final request = _CoverRead(key)..viewers.add(viewer);
    _pending[key] = request;
    _waiting.add(request);
    _schedule();
    return request.result.future;
  }

  void _schedule() {
    if (_waiting.isEmpty) return;
    _orderedAt = null;
    // Coalesce the tiles built in this frame. A microtask runs after the
    // synchronous build/layout pass without requesting another frame.
    if (!_scheduled) {
      _scheduled = true;
      scheduleMicrotask(() {
        _scheduled = false;
        if (mounted) _drain();
      });
    }
  }

  void _discard(_CoverRead item) {
    if (identical(_pending[item.key], item)) _pending.remove(item.key);
    item.result.complete();
  }

  void _drain() {
    if (_waiting.isEmpty) return;
    if (!_active) {
      _ready = 0;
      _orderedAt = null;
      _waiting.removeWhere((item) {
        if (item.needed) return false;
        _discard(item);
        return true;
      });
      return;
    }
    // Keep room for opening books and loading the next shelf page. Drop
    // transient rows from a fling before they reach the native bridge.
    final limit = _trimmed
        ? 1
        : widget.settings.maxPerformanceMode
        ? 4
        : 6;
    final frame = WidgetsBinding.instance.currentSystemFrameTimeStamp;
    if (_orderedAt != frame && (_reading < limit || _waiting.length > 32)) {
      // Stable partition once per layout, even when many reads finish
      // together. Retain mounted prefetch rows behind visible copies.
      _orderedAt = frame;
      final nearby = <_CoverRead>[];
      final deferred = <_CoverRead>[];
      final count = _waiting.length;
      for (var i = 0; i < count; i++) {
        final item = _waiting.removeFirst();
        if (!item.needed) {
          _discard(item);
        } else {
          switch (item.reach) {
            case _CoverReach.visible:
              _waiting.addLast(item);
            case _CoverReach.nearby:
              (_trimmed ? deferred : nearby).add(item);
            case _CoverReach.hidden:
              deferred.add(item);
          }
        }
      }
      _waiting.addAll(nearby);
      _ready = _waiting.length;
      _waiting.addAll(deferred);
    }
    while (_reading < limit && _ready > 0) {
      _ready--;
      final item = _waiting.removeFirst();
      if (!item.needed) {
        _discard(item);
        continue;
      }
      final retained = _recent[item.key];
      if (retained != null) {
        _pending.remove(item.key);
        item.result.complete(retained);
        continue;
      }
      _reading++;
      unawaited(_fetch(item));
    }
  }

  Future<void> _fetch(_CoverRead request) async {
    final key = request.key;
    var deferred = false;
    bool current() =>
        mounted &&
        key.generation == _generation &&
        identical(_pending[key], request) &&
        request.needed;
    try {
      final library = key.library;
      final value = library is ShelfCoverReader
          ? await (library as ShelfCoverReader).shelfCover(
              key.id,
              _quality.maxPixels,
            )
          : await library.cover(key.id);
      if (!current()) {
        request.result.complete();
        return;
      }
      // The bridge read itself cannot be cancelled. Avoid retaining or
      // decoding late bytes in a hidden tile, but keep its Future alive.
      final reach = _active ? request.reach : _CoverReach.hidden;
      if (value != null &&
          (reach == _CoverReach.hidden ||
              _trimmed && reach != _CoverReach.visible)) {
        deferred = true;
        _waiting.addLast(request);
        _orderedAt = null;
        return;
      }
      if (value != null &&
          !_trimmed &&
          !widget.settings.incognito &&
          _session?.hidden != true &&
          value.buffer.lengthInBytes <= _budget) {
        while (_recent.length >= _maxEntries ||
            _bytes + value.buffer.lengthInBytes > _budget) {
          _bytes -= _recent.remove(_recent.keys.first)!.buffer.lengthInBytes;
        }
        _bytes += value.buffer.lengthInBytes;
        _recent[key] = value;
      }
      request.result.complete(value);
    } catch (error, stack) {
      if (current()) {
        request.result.completeError(error, stack);
      } else {
        request.result.complete();
      }
    } finally {
      _reading--;
      if (!deferred && identical(_pending[key], request)) _pending.remove(key);
      if (mounted) _drain();
    }
  }

  @override
  Widget build(BuildContext context) => NotificationListener<Notification>(
    onNotification: (event) {
      // Cached rows can enter the viewport without rebuilding. Wake only
      // on settled scrolling or layout changes, including horizontal tabs.
      if (event is ScrollEndNotification ||
          event is ScrollMetricsNotification) {
        _schedule();
      }
      return false;
    },
    child: _LocalCovers(
      this,
      _generation,
      _quality,
      suspendTiles: _trimmed && !TickerMode.valuesOf(context).enabled,
      child: widget.child,
    ),
  );
}

class _LocalCovers extends InheritedWidget {
  const _LocalCovers(
    this.window,
    this.generation,
    this.quality, {
    required this.suspendTiles,
    required super.child,
  });
  final _BookCoverWindowState window;
  final int generation;
  final ThumbnailQuality quality;
  final bool suspendTiles;

  @override
  bool updateShouldNotify(_LocalCovers old) =>
      window != old.window ||
      generation != old.generation ||
      suspendTiles != old.suspendTiles ||
      quality != old.quality;
}

/// Shared by library, resume, history, and book details.
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.book,
    required this.library,
    required double this.width,
    this.missingLabel,
  });

  /// BookTile already sizes and clips the cover together with its overlays.
  const BookCover.inTile({
    super.key,
    required this.book,
    required this.library,
    this.missingLabel,
  }) : width = null;

  final Book book;
  final LibraryRepository library;
  final double? width;
  final Widget? missingLabel;

  _CoverKey _identity(_LocalCovers? covers) => (
    library: library,
    id: book.id,
    fetchedAt: book.fetchedAt,
    updated: book.lastUpdated,
    generation: covers?.generation,
  );

  @override
  Widget build(BuildContext context) {
    if (width == null && !book.hasCover) {
      return MissingBookCover(seed: book.id, label: missingLabel);
    }
    final covers = context.dependOnInheritedWidgetOfExactType<_LocalCovers>();
    final identity = _identity(covers);
    final cached = book.hasCover ? covers?.window.peek(identity) : null;
    return BookArtwork(
      identity: (identity, book.hasCover),
      seed: book.id,
      width: width,
      missingLabel: missingLabel,
      initialBytes: cached,
      load: book.hasCover
          ? () =>
                covers?.window.read(context, identity) ?? library.cover(book.id)
          : null,
    );
  }
}

/// Keep the last load through unrelated layout changes. A different book,
/// installation or image URL gets a new request and a fresh fallback.
class BookArtwork extends StatelessWidget {
  const BookArtwork({
    super.key,
    required this.identity,
    required this.seed,
    required this.width,
    this.missingLabel,
    this.initialBytes,
    this.load,
  });
  final Object identity;
  final int seed;

  /// A null width fills a tight, already rounded tile.
  final double? width;
  final Widget? missingLabel;

  /// Optional already-cached bytes so the image paints on frame 0 without
  /// flashing a shimmer placeholder when scrolling back into view.
  final Uint8List? initialBytes;
  final Future<Uint8List?> Function()? load;

  @override
  Widget build(BuildContext context) {
    final fallback = MissingBookCover(seed: seed, label: missingLabel);
    final read = load;
    final initial = initialBytes;
    // The visibility gate decides whether the image subtree mounts at all.
    // In opaque mode hidden tiles never schedule a read or a raster decode.
    final content = read == null && initial == null
        ? fallback
        : CoveredArt(
            key: ValueKey(identity),
            child: _CoverImage(
              initialBytes: initial,
              load: read,
              fallback: fallback,
              width: width,
            ),
          );
    final w = width;
    if (w == null) return content;
    return Container(
      width: w,
      height: w * Space.coverRatio,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: Space.book),
      child: content,
    );
  }
}

class _CoverImage extends StatefulWidget {
  const _CoverImage({
    this.initialBytes,
    this.load,
    required this.fallback,
    required this.width,
  });
  final Uint8List? initialBytes;
  final Future<Uint8List?> Function()? load;
  final MissingBookCover fallback;
  final double? width;

  @override
  State<_CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<_CoverImage> {
  Future<Uint8List?>? _bytes;
  ValueNotifier<bool>? _scrolling;
  ResizeImage? _decoded;
  bool _evictOnDispose = false;

  void _release({bool evict = false}) {
    final old = _decoded;
    _decoded = null;
    if (evict && old != null) unawaited(old.evict());
  }

  void _listen(ValueNotifier<bool>? scrolling) {
    if (identical(scrolling, _scrolling)) return;
    _scrolling?.removeListener(_settled);
    _scrolling = scrolling;
    _scrolling?.addListener(_settled);
  }

  bool _deferFixedCover() {
    // Restrict fixed artwork to lazy rows. A pinned header can share the
    // same scroll position, and remote artwork owns its own loading policy.
    final sliver = context.findAncestorRenderObjectOfType<RenderSliver>();
    if (sliver is! RenderSliverMultiBoxAdaptor) return false;
    final tile = context.findAncestorWidgetOfExactType<BookCover>();
    if (tile == null) return false;
    final covers = context.getInheritedWidgetOfExactType<_LocalCovers>();
    if (covers == null) return true;
    final key = tile._identity(covers);
    // A previous row may already have the bytes or be sharing a read.
    return !covers.window._recent.containsKey(key) &&
        !covers.window._pending.containsKey(key);
  }

  // A fast fling may visit hundreds of covers. Each surviving tile listens
  // for idle once, without requesting additional frames while it is moving.
  void _settled() {
    if (_scrolling?.value != false) return;
    _listen(null);
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      if (mounted && _bytes == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _listen(null);
    // Keep decoded thumbnails warm in Flutter's bounded ImageCache during
    // normal scrolling; only evict eagerly under incognito or privacy suspend.
    _release(evict: _evictOnDispose);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    final enabled = TickerMode.valuesOf(context).enabled;
    final covers = context.dependOnInheritedWidgetOfExactType<_LocalCovers>();
    final settings = covers?.window.settings ?? ReadingScope.maybeOf(context);
    _evictOnDispose =
        settings?.incognito == true || covers?.suspendTiles == true;
    // A covered route can retain completed futures and live decodes even
    // after its LRU is empty. Leave remote artwork and the reveal gate alone.
    if (!enabled && _bytes != null) {
      if (covers?.suspendTiles == true &&
          context.findAncestorWidgetOfExactType<BookCover>() != null) {
        _bytes = null;
        _release(evict: true);
      }
    }
    if (_bytes == null) {
      final initial = widget.initialBytes;
      if (initial != null) {
        // Cached bytes paint synchronously on frame 0 without waiting for
        // scroll-idle deferral or an async Future turn.
        _bytes = SynchronousFuture<Uint8List?>(initial);
      } else {
        if (!enabled) {
          _listen(null);
          return widget.fallback;
        }
        if (Scrollable.recommendDeferredLoadingForContext(context) &&
            !MediaQuery.accessibleNavigationOf(context) &&
            (w == null || _deferFixedCover())) {
          final scrolling = Scrollable.maybeOf(context)
              ?.position
              .isScrollingNotifier;
          if (scrolling?.value == true) {
            _listen(scrolling);
            return widget.fallback;
          }
        }
        _bytes = widget.load?.call() ?? SynchronousFuture<Uint8List?>(null);
      }
    } else if (_decoded == null && enabled) {
      // A retained tab can become active without scrolling or replacing
      // this tile's pending future.
      covers?.window._schedule();
    }
    _listen(null);
    if (w == null) {
      return LayoutBuilder(builder: (_, box) => _image(box.maxWidth));
    }
    return _image(w);
  }

  Widget _image(double width) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return widget.fallback;
      }
      final bytes = snapshot.data;
      if (bytes == null || !width.isFinite || width <= 0) {
        return widget.fallback;
      }
      final window = context.dependOnInheritedWidgetOfExactType<_LocalCovers>();
      final settings = window?.window.settings ?? ReadingScope.maybeOf(context);
      final ratio = MediaQuery.devicePixelRatioOf(context);
      final pixels =
          settings?.coverDecodeBudget(width, ratio) ??
          (width * ratio).ceil().clamp(1, ThumbnailQuality.high.maxPixels);
      if (_decoded?.width != pixels) {
        _release(evict: _evictOnDispose);
        // Width alone can expand a very tall or narrow cover far beyond
        // the tile's pixel budget. Preserve its aspect ratio on both axes.
        _decoded = ResizeImage(
          MemoryImage(bytes),
          width: pixels,
          height: (pixels * Space.coverRatio).ceil(),
          policy: ResizeImagePolicy.fit,
        );
      }
      return Image(
        image: _decoded!,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, wasSynchronouslyLoaded) =>
            wasSynchronouslyLoaded || frame != null ? child : widget.fallback,
        errorBuilder: (_, _, _) => widget.fallback,
      );
    },
  );
}

/// The header's decorative copy must not magnify a second placeholder
/// while artwork is loading or if the cover cannot be decoded.
class BookCoverBackdrop extends InheritedWidget {
  const BookCoverBackdrop({super.key, required super.child});

  @override
  bool updateShouldNotify(BookCoverBackdrop oldWidget) => false;
}

class MissingBookCover extends StatelessWidget {
  const MissingBookCover({super.key, required this.seed, this.label});

  final int seed;
  final Widget? label;

  @override
  Widget build(BuildContext context) {
    if (context.getInheritedWidgetOfExactType<BookCoverBackdrop>() != null) {
      return const SizedBox.expand();
    }
    final base = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff363636)
        : const Color(0xffe6e6e6);
    final animate =
        activeMotion(context, loading: true) &&
        !Scrollable.recommendDeferredLoadingForContext(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (animate)
          _CoverShimmer(key: ValueKey(seed), base: base)
        else
          ColoredBox(color: base),
        if (label != null)
          Align(alignment: AlignmentDirectional.bottomStart, child: label),
      ],
    );
  }
}

/// A single pass also works for books that will never receive artwork.
/// Repaint only the background, leaving captions and badges in place.
class _CoverShimmer extends StatefulWidget {
  const _CoverShimmer({super.key, required this.base});

  final Color base;

  @override
  State<_CoverShimmer> createState() => _CoverShimmerState();
}

class _CoverShimmerState extends State<_CoverShimmer>
    with SingleTickerProviderStateMixin {
  late final _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..forward();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _CoverSweep(widget.base, Directionality.of(context), _sweep),
    ),
  );
}

class _CoverSweep extends CustomPainter {
  _CoverSweep(this.base, this.direction, this.sweep) : super(repaint: sweep);

  final Color base;
  final TextDirection direction;
  final Animation<double> sweep;

  late final List<Color> _band = _shades();

  List<Color> _shades() {
    final strength = base.computeLuminance() > .5 ? .68 : .14;
    Color shade(double amount) =>
        Color.lerp(base, Colors.white, strength * amount)!;
    return [
      base,
      shade(.08),
      shade(.42),
      shade(.88),
      shade(1),
      shade(.88),
      shade(.42),
      shade(.08),
      base,
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final paint = Paint()..color = base;
    if (sweep.value > 0 && sweep.value < 1) {
      final x = 4.8 * sweep.value - 2.4;
      paint.shader = LinearGradient(
        begin: AlignmentDirectional(x - 1.1, -.14),
        end: AlignmentDirectional(x + 1.1, .14),
        colors: _band,
      ).createShader(bounds, textDirection: direction);
    }
    canvas.drawRect(bounds, paint);
  }

  @override
  bool shouldRepaint(_CoverSweep old) =>
      old.base != base || old.direction != direction || old.sweep != sweep;
}
