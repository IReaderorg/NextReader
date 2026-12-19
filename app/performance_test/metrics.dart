// Pure calculations shared by the device, browser and deterministic checks.
Map<String, int>? percentiles(List<int> values) {
  if (values.isEmpty) return null;
  final ordered = values.toList(growable: false)..sort();
  int rank(int percent) =>
      ordered[((ordered.length * percent + 99) ~/ 100) - 1];
  return {
    'samples': ordered.length,
    'p50Us': rank(50),
    'p95Us': rank(95),
    'p99Us': rank(99),
    'maxUs': ordered.last,
  };
}

double? _percent(num count, int total) =>
    total == 0 ? null : (10000 * count / total).round() / 100;

final class FrameWindow {
  FrameWindow(this.targetHz, {this.capacity = 8192});

  final int targetHz, capacity;
  final _pending = <int>{};
  final _intervals = <int>[],
      _build = <int>[],
      _raster = <int>[],
      _span = <int>[];
  int? _previous;
  int _frames = 0;
  bool _truncated = false;

  /// Observe frames already requested by Flutter. An observer must never ask
  /// for another frame merely to obtain a sample during an idle period.
  void tick(int number, int timestampUs) {
    if (_frames >= capacity) {
      _truncated = true;
      return;
    }
    _frames++;
    final previous = _previous;
    if (previous != null && timestampUs > previous) {
      _intervals.add(timestampUs - previous);
    }
    _previous = timestampUs;
    if (number >= 0) _pending.add(number);
  }

  /// FrameTiming can be batched. Accept only frames observed inside this
  /// window and at most one callback for each engine frame number.
  bool engine(int number, int buildUs, int rasterUs, int spanUs) {
    if (buildUs < 0 || rasterUs < 0 || spanUs < 0 || !_pending.remove(number)) {
      return false;
    }
    _build.add(buildUs);
    _raster.add(rasterUs);
    _span.add(spanUs);
    return true;
  }

  bool get waiting => _pending.isNotEmpty;

  int _slow(int hz) {
    var count = 0;
    for (var i = 0; i < _build.length; i++) {
      if (_build[i] * hz > 1000000 || _raster[i] * hz > 1000000) count++;
    }
    return count;
  }

  Map<String, Object?> get json {
    final slow = _slow(targetHz);
    final gaps = _intervals.where((us) => us * targetHz > 1500000).length;
    return {
      'frames': _frames,
      'timedFrames': _build.length,
      'truncated': _truncated,
      'interval': percentiles(_intervals),
      'longIntervals': gaps,
      'longIntervalPct': _percent(gaps, _intervals.length),
      'build': percentiles(_build),
      'raster': percentiles(_raster),
      'totalSpan': percentiles(_span),
      'slowPipeline60': _build.isEmpty ? null : _slow(60),
      'slowPipeline120': _build.isEmpty ? null : _slow(120),
      'slowPipelinePct': _percent(slow, _build.length),
    };
  }
}

/// Parse only process user/system ticks from Linux's self stat snapshot.
/// The process name can contain spaces and closing parentheses.
int? processCpuUs(String raw, int ticksPerSecond) {
  if (ticksPerSecond <= 0) return null;
  final close = raw.lastIndexOf(')');
  if (close < 0) return null;
  final fields = raw.substring(close + 1).trim().split(RegExp(r'\s+'));
  if (fields.length < 13) return null;
  final user = int.tryParse(fields[11]), system = int.tryParse(fields[12]);
  if (user == null || system == null || user < 0 || system < 0) return null;
  return (user + system) * 1000000 ~/ ticksPerSecond;
}

final class Usage {
  const Usage({this.rss, this.peak, this.cpu});
  final int? rss, peak, cpu;

  Map<String, Object?> since(Usage previous, int elapsedUs) {
    final delta = cpu == null || previous.cpu == null
        ? null
        : cpu! - previous.cpu!;
    final available = delta != null && delta >= 0;
    return {
      'rssBeforeBytes': previous.rss,
      'rssAfterBytes': rss,
      'rssDeltaBytes': rss == null || previous.rss == null
          ? null
          : rss! - previous.rss!,
      'processPeakRssBytes': peak,
      'cpuUs': available ? delta : null,
      'cpuOneCorePct': available ? _percent(delta, elapsedUs) : null,
    };
  }
}
