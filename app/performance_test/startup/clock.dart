/// Synchronize a launch-relative native clock with the Dart VM timeline.
/// The native read falls somewhere between the two Dart observations.
/// Intersect intervals to bound uncertainty without assuming symmetric IPC.
final class ProbeClock {
  int? _lo, _hi;

  void add(int beforeUs, int afterUs, int sinceOriginUs) {
    if (afterUs < beforeUs || sinceOriginUs < 0) throw StateError('clock');
    final from = beforeUs - sinceOriginUs;
    final to = afterUs - sinceOriginUs;
    final lo = _lo == null || from > _lo! ? from : _lo!;
    final hi = _hi == null || to < _hi! ? to : _hi!;
    if (lo > hi) throw StateError('clock');
    _lo = lo;
    _hi = hi;
  }

  // Include one millisecond for Process.getStartElapsedRealtime() precision.
  int get boundUs => ((_hi! - _lo! + 1) ~/ 2) + 1000;

  int elapsed(int finishUs) {
    if (_lo == null || boundUs > 25000) throw StateError('clock');
    return delta((_lo! + _hi!) ~/ 2, finishUs);
  }

  int delta(int startedUs, int finishUs) {
    final value = finishUs - startedUs;
    if (value <= 0 || value > 60000000) throw StateError('timing');
    return value;
  }
}
