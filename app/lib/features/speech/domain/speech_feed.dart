import 'dart:async';

import 'speech.dart';

/// One connection shared across all screens. A reader can observe without
/// starting the native service or opening an event channel.
class SpeechFeed {
  SpeechFeed(this._events);
  final Stream<SpeechState> _events;
  final _updates = StreamController<SpeechState>.broadcast(sync: true);
  StreamSubscription<SpeechState>? _subscription;
  SpeechState? _last;
  int _users = 0;

  late final Stream<SpeechState> passive = _watch(false);
  late final Stream<SpeechState> changes = _watch(true);

  Stream<SpeechState> _watch(bool active) => Stream.multi((sink) {
    final last = _last;
    if (last != null || !active) sink.add(last ?? const SpeechState());
    final sub = _updates.stream.listen(sink.add);
    if (active) {
      _users++;
      _subscription ??= _events.listen(
        _publish,
        onError: (Object _) => _publish(
          const SpeechState(
            phase: SpeechPhase.failed,
            error: 'Speech is unavailable on this device.',
          ),
        ),
        onDone: () {
          _subscription = null;
          _publish(const SpeechState());
        },
      );
    }
    sink.onCancel = () async {
      if (active) {
        _users--;
        _releaseIfIdle();
      }
      await sub.cancel();
    };
  }, isBroadcast: true);

  void _publish(SpeechState state) {
    _last = state;
    _updates.add(state);
    _releaseIfIdle();
  }

  void _releaseIfIdle() {
    if (_users != 0) return;
    switch (_last?.phase) {
      case null || SpeechPhase.idle || SpeechPhase.failed:
        unawaited(_subscription?.cancel());
        _subscription = null;
        _last = null;
      default:
        break;
    }
  }
}
