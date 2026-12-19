import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase, FrameTiming, FlutterView;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

typedef Target = ({Element element, Offset point, int frame});

/// Only intercept frames already requested by production code. Match the
/// actual frame number to the engine raster finish, never callback delivery.
final class Frames with WidgetsBindingObserver {
  Frames(this.view) {
    _binding.addObserver(this);
    _binding.addTimingsCallback(_timings);
  }
  final FlutterView view;
  final _binding = WidgetsBinding.instance;
  final _finishes = <int, int>{};
  bool _active = true;
  MediaQueryData? _viewport;
  double? _frequency;
  int visitsUs = 0;
  bool _interrupted = false;

  void dispose() {
    _active = false;
    _binding.removeTimingsCallback(_timings);
    _binding.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_viewport != null && state != AppLifecycleState.resumed) {
      _interrupted = true;
    }
  }

  void check() {
    if (_interrupted ||
        !_active ||
        _binding.lifecycleState != AppLifecycleState.resumed) {
      throw StateError('interrupted');
    }
    final actual = MediaQueryData.fromView(view);
    _viewport ??= actual;
    _frequency ??= view.display.refreshRate;
    if (_viewport != actual || _frequency != view.display.refreshRate) {
      throw StateError('viewport');
    }
  }

  void _timings(List<FrameTiming> rows) {
    for (final row in rows) {
      if (_finishes.length >= 1024) {
        _interrupted = true;
        return;
      }
      _finishes[row.frameNumber] = row.timestampInMicroseconds(
        FramePhase.rasterFinish,
      );
    }
  }

  int get first => _finishes.values.reduce((a, b) => a < b ? a : b);

  Future<int> raster(Target target) async {
    final waiting = Stopwatch()..start();
    while (!_finishes.containsKey(target.frame) &&
        waiting.elapsedMilliseconds < 2000) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    check();
    final finish = _finishes[target.frame];
    if (finish == null || finish > Timeline.now) {
      throw StateError('missing raster');
    }
    return finish;
  }

  bool _hit(RenderBox box, Offset point) {
    final result = HitTestResult();
    _binding.hitTestInView(result, point, view.viewId);
    for (final hit in result.path) {
      Object? item = hit.target;
      while (item is RenderObject) {
        if (identical(item, box)) return true;
        item = item.parent;
      }
    }
    return false;
  }

  Target? _find<T extends Widget>(bool Function(T) matches, bool interactive) {
    final screen = Offset.zero & (view.physicalSize / view.devicePixelRatio);
    Target? found;
    void visit(Element element) {
      if (found != null || !element.mounted) return;
      final widget = element.widget;
      if (widget is Offstage && widget.offstage ||
          widget is FadeTransition && widget.opacity.value <= 0) {
        return;
      }
      if (widget is T && matches(widget)) {
        final object = element.findRenderObject();
        if (object is! RenderBox || !object.attached || !object.hasSize) return;
        final bounds = MatrixUtils.transformRect(
          object.getTransformTo(null),
          Offset.zero & object.size,
        ).intersect(screen);
        if (!bounds.isFinite || bounds.width < 20 || bounds.height < 20) return;
        final point = bounds.center;
        if (interactive && !_hit(object, point)) return;
        found = (
          element: element,
          point: point,
          frame: _binding.platformDispatcher.frameData.frameNumber,
        );
        return;
      }
      element.visitChildElements(visit);
    }

    final start = Timeline.now;
    _binding.rootElement?.visitChildElements(visit);
    visitsUs += Timeline.now - start;
    return found;
  }

  Future<Target> next<T extends Widget>(
    bool Function(T) matches, {
    bool interactive = true,
  }) {
    final target = Completer<Target>();
    void look(Duration _) {
      if (!_active || target.isCompleted) return;
      if (_binding.lifecycleState == AppLifecycleState.resumed) {
        final found = _find<T>(matches, interactive);
        if (found != null) {
          target.complete(found);
          return;
        }
      }
      _binding.addPostFrameCallback(look);
    }

    _binding.addPostFrameCallback(look);
    return target.future.timeout(const Duration(seconds: 12));
  }

  int _pointer = 1000;
  int tap(Target target) {
    check();
    if (!target.element.mounted) throw StateError('stale target');
    final pointer = _pointer++;
    final start = Timeline.now;
    _binding.handlePointerEvent(
      PointerDownEvent(
        viewId: view.viewId,
        pointer: pointer,
        position: target.point,
        timeStamp: Duration(microseconds: start),
      ),
    );
    _binding.handlePointerEvent(
      PointerUpEvent(
        viewId: view.viewId,
        pointer: pointer,
        position: target.point,
        timeStamp: Duration(microseconds: Timeline.now),
      ),
    );
    return start;
  }
}
