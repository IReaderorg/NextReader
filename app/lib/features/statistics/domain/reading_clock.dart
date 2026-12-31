import 'dart:async';
import 'dart:math';

import 'statistics.dart';

typedef ReadingPlace = ({int bookId, int index});
typedef _Activity = ({ReadingPlace place, bool listening});

extension ReadingGoalEdits on StatisticsRepository {
  /// The clock checkpoints reads. Resolve the writer on its backing store
  /// so only repositories with atomic goal updates advertise that capability.
  SaveReadingGoals get goalWriter {
    final owner = this;
    return SaveReadingGoals(owner is ReadingClock ? owner.repository : owner);
  }
}

/// One monotonic stopwatch, shared by reading and narration. A checkpoint
/// always carries the cumulative duration for one chapter, mode and civil day.
class ReadingClock implements StatisticsRepository, DetailedReadingStats {
  ReadingClock(
    this.repository, {
    int Function()? milliseconds,
    DateTime Function()? now,
    this.onError,
    this.onSessionEnded,
  }) : _now = now ?? DateTime.now {
    final watch = Stopwatch()..start();
    _elapsed = milliseconds ?? () => watch.elapsedMilliseconds;
  }
  final StatisticsRepository repository;
  final void Function()? onError;
  final void Function()? onSessionEnded;
  final DateTime Function() _now;
  late final int Function() _elapsed;
  final _random = Random.secure();
  bool _enabled = true, _foreground = true, _closed = false;
  Future<void> _writes = Future.value();
  int _generation = 0;
  Timer? _timer;
  ReadingPlace? _visible, _narrated;
  double _read = 0, _heard = 0;
  _Activity? _active;
  late int _start, _day, _localHour;
  late String _id;
  double _value = 0;

  /// Invalidate outstanding checkpoints without creating a last checkpoint
  /// for a chapter the user has just removed from the device.
  void forgetPlaces() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _active = null;
    _visible = null;
    _narrated = null;
    _read = _heard = _value = 0;
  }

  void show(ReadingPlace? place, double fraction) {
    _visible = place;
    _read = fraction;
    _select();
  }

  void progress(double fraction) {
    _read = fraction;
    if (_active?.listening == false) _value = fraction;
  }

  void listen(ReadingPlace? place, double fraction) {
    _narrated = _enabled ? place : null;
    _heard = fraction;
    _select();
  }

  void configure({required bool enabled, required bool foreground}) {
    if (!enabled && _enabled) {
      _generation++;
      _narrated = null;
    }
    _enabled = enabled;
    _foreground = foreground;
    _select();
  }

  void _select() {
    final place = _narrated ?? _visible;
    final next = (_closed || !_enabled || !_foreground || place == null)
        ? null
        : (place: place, listening: _narrated != null);
    if (_active != next) {
      final ending = _enabled && _active != null;
      if (ending) _snapshot();
      _active = next;
      _timer?.cancel();
      _timer = null;
      if (next != null) {
        _begin(_elapsed(), _now());
        _timer = Timer.periodic(const Duration(minutes: 1), (_) => _snapshot());
      } else if (ending && onSessionEnded != null) {
        final notify = onSessionEnded!;
        unawaited(
          _writes.then((_) {
            if (_enabled) notify();
          }),
        );
      }
    }
    _value = _narrated == null ? _read : _heard;
  }

  void _begin(int start, DateTime local) {
    _id = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    _start = start;
    _day = readingDay(local);
    _localHour = local.hour;
  }

  void _snapshot() {
    final active = _active;
    if (active == null || !_enabled) return;
    final current = _elapsed();
    final now = _now();
    final day = readingDay(now);
    if (day != _day) {
      final midnight = DateTime(now.year, now.month, now.day);
      final since = now.difference(midnight).inMilliseconds;
      // Split only at a real forward crossing. A time-zone change must not
      // manufacture elapsed time or give an event a negative duration.
      final boundary =
          day == _day + 1 && since >= 0 && since <= current - _start
          ? current - since
          : current;
      _enqueue(active, boundary - _start);
      _begin(boundary, boundary < current ? midnight : now);
    }
    _enqueue(active, current - _start);
  }

  ReadingSession? _sample(_Activity active, int elapsed) {
    if (elapsed < 5000) return null;
    return (
      sessionId: _id,
      localHour: _localHour,
      bookId: active.place.bookId,
      index: active.place.index,
      day: _day,
      elapsedMs: elapsed,
      progress: _value.clamp(0.0, 1.0),
      listening: active.listening,
    );
  }

  void _enqueue(_Activity active, int elapsed) {
    final session = _sample(active, elapsed);
    if (session == null) return;
    final epoch = _generation;
    _writes = _writes.then((_) => _record(session, epoch));
  }

  Future<void> _record(ReadingSession session, int epoch) async {
    if (epoch != _generation || !_enabled) return;
    try {
      await repository.recordReading(session);
    } catch (_) {
      onError?.call();
    }
  }

  Future<void> checkpoint() {
    _snapshot();
    return _writes;
  }

  Future<void> close() {
    _closed = true;
    _select();
    return _writes;
  }

  @override
  Future<ReadingStatistics> readingStatistics(int today) async {
    await checkpoint();
    return repository.readingStatistics(today);
  }

  @override
  Future<List<ReadingHour>?> readingHours(int day) async {
    final owner = repository;
    if (owner is! DetailedReadingStats) return null;
    await checkpoint();
    return (owner as DetailedReadingStats).readingHours(day);
  }

  @override
  Future<ReadingResetPlan?> reviewReset() async {
    final owner = repository;
    if (owner is! DetailedReadingStats) return null;
    await checkpoint();
    return (owner as DetailedReadingStats).reviewReset();
  }

  @override
  Future<bool> applyReset(String revision) {
    final owner = repository;
    if (_closed || owner is! DetailedReadingStats) return Future.value(false);
    final epoch = _generation;
    // Keep playback running. A checkpoint made during the reset must start
    // a fresh interval so it cannot put pre-reset listening time back.
    final active = _active;
    ReadingSession? tail;
    if (active != null) {
      final now = _now();
      if (readingDay(now) != _day) _snapshot();
      final boundary = _elapsed();
      tail = _sample(active, boundary - _start);
      _begin(boundary, now);
    }
    final reset = _writes.then((_) async {
      if (_closed || epoch != _generation) return false;
      final applied = await (owner as DetailedReadingStats).applyReset(
        revision,
      );
      // A stale review made no change. Keep the unflushed interval too.
      // An uncertain transport failure must never replay cleared activity.
      if (!applied && tail != null) await _record(tail, epoch);
      return applied;
    });
    _writes = reset.then<void>((_) {}, onError: (Object _) {});
    return reset;
  }

  @override
  Future<void> clearReadingStatistics() async {
    _generation++;
    _begin(_elapsed(), _now());
    final reset = _writes.then((_) => repository.clearReadingStatistics());
    _writes = reset.catchError((Object _) {});
    return reset;
  }

  @override
  Future<bool> recordReading(ReadingSession session) async =>
      _enabled && !_closed && await repository.recordReading(session);

  @override
  Future<void> setReadingGoals(ReadingGoals goals) =>
      repository.setReadingGoals(goals);
}
