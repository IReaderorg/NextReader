import 'dart:async';

import 'playback.dart';
import 'speech.dart';

/// Prefetch one chapter. Native playback owns the transition and can keep
/// reading when the sheet is closed or Flutter is suspended.
class NarrationSequence {
  NarrationSequence(this._repository, {Stream<SpeechState>? transitions})
    : _transitions = transitions ?? _repository.changes;
  final Stream<SpeechState> _transitions;

  final SpeechRepository _repository;
  final _updates = StreamController<void>.broadcast();
  Stream<void> get updates => _updates.stream;
  StreamSubscription<SpeechState>? _subscription;
  NarrationLoader? _load;
  String? _origin;
  String? _current;
  String? _queued;
  int _offset = 0;
  int _generation = 0;

  SpeechState? _latest;
  SpeechState? get latest => _latest;
  bool _loadFailed = false;
  bool get loadFailed => _loadFailed;
  bool _lastChapter = false;
  bool get lastChapter => _lastChapter;

  bool owns(String selected, String? playing) =>
      playing != null &&
      (selected == _origin || selected == _current || selected == playing) &&
      (playing == _current || playing == _queued);

  Future<void> enable(
    String id,
    NarrationLoader load, {
    SpeechState? current,
  }) async {
    if (_subscription != null) await disable();
    _origin = _current = id;
    _latest = current;
    _load = load;
    _subscription = _transitions.listen(
      _onPlayback,
      onDone: _reset,
      onError: (Object _) => _reset(),
    );
    await _prepare();
  }

  Future<void> disable() async {
    final id = _current;
    final clear = _queued != null;
    _reset();
    if (id != null && clear) await _repository.enqueue(id, null);
  }

  void _onPlayback(SpeechState state) {
    final id = state.chapterId;
    if (id == null ||
        state.phase == SpeechPhase.failed ||
        state.phase == SpeechPhase.idle) {
      _reset();
      return;
    }
    _latest = state;
    if (id == _current) return;
    if (id != _queued) {
      _reset();
      return;
    }
    _current = id;
    _queued = null;
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    final generation = ++_generation;
    final id = _current!;
    try {
      final chapter = await _load!(++_offset);
      if (generation != _generation) return;
      if (chapter == null) {
        _lastChapter = true;
        _load = null;
        return;
      }
      if (chapter.text.length > 2000000 ||
          chapter.text.trim().isEmpty ||
          chapter.id == id) {
        throw const FormatException('Invalid next chapter');
      }
      _queued = chapter.id;
      await _repository.enqueue(id, chapter);
    } catch (_) {
      if (generation != _generation) return;
      _loadFailed = true;
      _queued = null;
      _load = null;
    } finally {
      if (generation == _generation) _updates.add(null);
    }
  }

  void _reset() {
    _generation++;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _current = _queued = _origin = null;
    _latest = null;
    _load = null;
    _offset = 0;
    _loadFailed = _lastChapter = false;
    _updates.add(null);
  }
}
