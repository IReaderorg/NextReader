import 'dart:async';

import 'playback.dart';
import 'speech.dart';

/// Prefetch one chapter. Native playback owns the transition and can keep
/// reading when the player is closed or Flutter is suspended.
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
  Narration? _queued;
  Narration? _confirmed;
  bool Function()? _local;
  bool _preparing = false;
  bool ownsLocal(bool Function() owner) => identical(_local, owner);

  /// Never expose speculative text until its native chapter ID is confirmed.
  Narration? playing(String? id) {
    if (id == null) return null;
    if (_queued?.id == id) return _queued;
    return _confirmed?.id == id ? _confirmed : null;
  }

  String? _switching;
  bool _automatic = false;
  bool get automatic => _automatic;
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
      (playing == _current || playing == _queued?.id);

  /// The cursor advances only on a confirmed native transition, never on a
  /// speculative load. A new reader anchored to the playing chapter starts at 0.
  int offsetFor(String selected, String? playing) {
    if (selected == playing ||
        selected != _origin ||
        !owns(selected, playing)) {
      return 0;
    }
    return _offset + (playing == _queued?.id ? 1 : 0);
  }

  Future<void> enable(
    String id,
    NarrationLoader load, {
    SpeechState? current,
    String? origin,
    int offset = 0,
    bool automatic = true,
    Narration? selected,
    bool Function()? localAllowed,
  }) async {
    if (_subscription != null) await disable();
    if (localAllowed?.call() == false) return;
    _bind(origin ?? id, id, offset, load, automatic, current);
    _confirmed = selected?.id == id ? selected : null;
    if (!automatic) return;
    if (selected?.translated == true) {
      final queue = _repository;
      if (queue is! LocalSpeechQueue || localAllowed == null) {
        _automatic = false;
        _load = null;
        return;
      }
      _local = localAllowed;
      final native = queue.latestSpeech;
      if (native?.chapterId == id) _latest = native;
      _advanceLocal();
    } else {
      await _prepare();
    }
  }

  void _bind(
    String origin,
    String current,
    int offset,
    NarrationLoader load,
    bool automatic,
    SpeechState? state,
  ) {
    _origin = origin;
    _current = current;
    _offset = offset;
    _automatic = automatic;
    _load = automatic ? load : null;
    _latest = state;
    _subscription = _transitions.listen(
      _onPlayback,
      onDone: _reset,
      onError: (Object _) => _reset(),
    );
  }

  /// Fetch on demand without disturbing active audio, then let the platform
  /// compare the original ID and switch without resetting pause or sleep.
  Future<bool> jump({
    required String origin,
    required String after,
    required int direction,
    required NarrationLoader load,
    required bool Function(int) available,
    required bool automatic,
    required bool Function() active,
  }) async {
    if (direction == 0 || _switching != null || !active()) return false;
    final offset = offsetFor(origin, after) + direction;
    if (!available(offset)) return false;
    final request = _generation;
    Narration? target;
    try {
      target = await load(offset);
    } catch (_) {
      return false;
    }
    if (!active() ||
        request != _generation ||
        _switching != null ||
        !available(offset) ||
        target == null ||
        !_valid(target, after)) {
      return false;
    }
    return replace(
      origin: origin,
      after: after,
      target: target,
      offset: offset,
      load: load,
      automatic: automatic,
      active: active,
    );
  }

  /// Replace an active text variant through the same compare-and-switch
  /// command as a chapter jump, preserving the pause state and native timer.
  Future<bool> replace({
    required String origin,
    required String after,
    required Narration target,
    required int offset,
    required NarrationLoader load,
    required bool automatic,
    required bool Function() active,
    void Function()? onAccepted,
  }) async {
    if (!active() || _switching != null || !_valid(target, after)) return false;
    _switching = target.id;
    try {
      if (!await _repository.switchChapter(after, target) ||
          _switching != target.id) {
        return false;
      }
      final received = _latest?.chapterId == target.id ? _latest : null;
      _reset();
      _bind(origin, target.id, offset, load, automatic, received);
      _confirmed = target;
      onAccepted?.call();
      _updates.add(null);
      if (automatic) unawaited(_prepare());
      return true;
    } finally {
      _switching = null;
    }
  }

  bool _valid(Narration chapter, String after) =>
      chapter.text.length <= 2000000 &&
      chapter.text.trim().isNotEmpty &&
      chapter.id != after;

  Future<void> disable() async {
    final id = _current;
    final clear = _queued != null;
    final local = _local != null;
    _reset();
    if (id != null && clear) {
      if (local) {
        await (_repository as LocalSpeechQueue).enqueueLocal(id, null);
      } else {
        await _repository.enqueue(id, null);
      }
    }
  }

  /// A translated successor belongs to this open player only. Leave the
  /// current chapter and any unrelated player's queue untouched.
  void revokeLocal(bool Function() owner) {
    if (!ownsLocal(owner)) return;
    final id = _current;
    final clear = _queued != null;
    _generation++;
    _preparing = false;
    _local = null;
    _load = null;
    _automatic = false;
    _queued = null;
    _loadFailed = true;
    if (id != null && clear) {
      unawaited((_repository as LocalSpeechQueue).enqueueLocal(id, null));
    }
    _updates.add(null);
  }

  void _advanceLocal() {
    final allowed = _local;
    if (allowed == null) return;
    if (!allowed() || _latest?.online == true) {
      revokeLocal(allowed);
      return;
    }
    if (!_preparing &&
        _queued == null &&
        _load != null &&
        _latest?.chapterId == _current &&
        _latest?.phase == SpeechPhase.speaking) {
      unawaited(_prepare());
    }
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
    if (id == _current || id == _switching) {
      if (id == _current && _switching == null) _advanceLocal();
      return;
    }
    if (id != _queued?.id) {
      _reset();
      return;
    }
    _current = id;
    _confirmed = _queued;
    // Very short chapters can finish before the enqueue acknowledgement.
    // The native transition supersedes that pending response.
    _generation++;
    _preparing = false;
    _offset++;
    _updates.add(null);
    _queued = null;
    if (_local != null) {
      _advanceLocal();
    } else {
      unawaited(_prepare());
    }
  }

  Future<void> _prepare() async {
    final generation = ++_generation;
    final id = _current!;
    _preparing = true;
    try {
      final chapter = await _load!(_offset + 1);
      if (generation != _generation) return;
      final allowed = _local;
      if (allowed != null && (!allowed() || _latest?.online == true)) {
        revokeLocal(allowed);
        return;
      }
      if (allowed != null &&
          (_latest?.chapterId != id ||
              _latest?.phase != SpeechPhase.speaking)) {
        return;
      }
      if (chapter == null) {
        _lastChapter = true;
        _load = null;
        return;
      }
      if (!_valid(chapter, id) || chapter.translated != (allowed != null)) {
        throw const FormatException('Invalid next chapter');
      }
      _queued = chapter;
      if (allowed == null) {
        await _repository.enqueue(id, chapter);
      } else {
        final accepted = await (_repository as LocalSpeechQueue).enqueueLocal(
          id,
          chapter,
        );
        if (generation != _generation) return;
        if (!accepted) {
          _queued = null;
          if (_latest?.phase != SpeechPhase.paused) revokeLocal(allowed);
        }
      }
    } catch (_) {
      if (generation != _generation) return;
      _loadFailed = true;
      _queued = null;
      _load = null;
    } finally {
      if (generation == _generation) {
        _preparing = false;
        _updates.add(null);
      }
    }
  }

  void _reset() {
    _generation++;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _current = _origin = _switching = null;
    _confirmed = _queued = null;
    _automatic = false;
    _latest = null;
    _load = null;
    _local = null;
    _preparing = false;
    _offset = 0;
    _loadFailed = _lastChapter = false;
    _updates.add(null);
  }
}
