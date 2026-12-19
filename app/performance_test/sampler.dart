import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'fixtures.dart';
import 'metrics.dart';
import 'usage_web.dart' if (dart.library.io) 'usage_io.dart';

/// One JSON document per line. The bounded summaries fit a single Android
/// log entry. The run nonce belongs to the transport and stays out of JSON.
final class RenderReport {
  RenderReport(this._nonce);

  final String _nonce;
  int _seq = 0;
  bool _closed = false;
  bool get closed => _closed;

  void write(String kind, Map<String, Object?> fields) {
    if (_closed) return;
    if (kind == 'failed' || kind == 'complete') _closed = true;
    final row = jsonEncode({
      'version': 1,
      'seq': _seq++,
      'kind': kind,
      ...fields,
    });
    debugPrintSynchronously('NextReader render $_nonce $row');
  }
}

final class FrameSampler {
  FrameSampler(this._work, this._report);
  final Workload _work;
  final RenderReport _report;
  final _binding = SchedulerBinding.instance;
  final _durations = <String, List<int>>{};
  bool _alive = false, _observing = false;
  FrameWindow? _window;

  void start() {
    _alive = true;
    if (!kIsWeb) _binding.addTimingsCallback(_timings);
    _binding.addPostFrameCallback(_frame);
  }

  void dispose() {
    if (!_alive) return;
    _alive = false;
    if (!kIsWeb) _binding.removeTimingsCallback(_timings);
  }

  void _frame(Duration _) {
    if (!_alive) return;
    if (_observing) {
      _window!.tick(
        kIsWeb ? -1 : _binding.platformDispatcher.frameData.frameNumber,
        _binding.currentSystemFrameTimeStamp.inMicroseconds,
      );
    }
    // addPostFrameCallback observes the next frame without scheduling one.
    _binding.addPostFrameCallback(_frame);
  }

  void _timings(List<FrameTiming> timings) {
    final window = _window;
    if (window == null) return;
    for (final timing in timings) {
      window.engine(
        timing.frameNumber,
        timing.buildDuration.inMicroseconds,
        timing.rasterDuration.inMicroseconds,
        timing.totalSpan.inMicroseconds,
      );
    }
  }

  Future<void> measure(
    String phase,
    int iteration,
    Future<void> Function() action, {
    bool repeated = true,
    bool continuous = false,
    Map<String, num> Function()? details,
  }) async {
    final window = FrameWindow(_work.targetHz);
    _window = window;
    final before = readUsage(_work.ticks);
    _observing = true;
    final watch = Stopwatch()..start();
    await action();
    watch.stop();
    _observing = false;
    final after = readUsage(_work.ticks);
    final us = watch.elapsedMicroseconds;
    // The engine delivers timings asynchronously, often in one-second
    // batches in release. Exclude collection and JSON costs from workload time.
    final wait = Stopwatch()..start();
    while (_alive && window.waiting && wait.elapsedMilliseconds < 1300) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    _window = null;
    final data = window.json;
    if (continuous && data['interval'] == null) throw StateError('no cadence');
    _report.write('phase', {
      'name': phase,
      'iteration': iteration,
      'condition': repeated ? (iteration == 0 ? 'first' : 'warm') : 'steady',
      'wallUs': us,
      'usage': after.since(before, us),
      'frames': data,
      if (details != null) 'counts': details(),
    });
    if (repeated && iteration > 0) (_durations[phase] ??= []).add(us);
  }

  Map<String, Object?> summary() => {
    for (final row in _durations.entries) row.key: percentiles(row.value),
  };
}
