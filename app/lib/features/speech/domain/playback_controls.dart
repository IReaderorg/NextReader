import 'dart:async';

import 'change_narration_text.dart';
import 'listening_book.dart';
import 'listening_preferences.dart';
import 'narration_sequence.dart';
import 'passage.dart';
import 'playback.dart';
import 'speech.dart';
import 'speech_server.dart';

enum PlaybackFailure implements Exception { unavailable, stale, olderMissing }

/// One player route controls one book. The platform continues to own audio,
/// queue transitions, interruption and the sleep deadline.
final class PlaybackControls {
  PlaybackControls({
    required this.opened,
    required this.repository,
    this.load,
    this.available,
    this.preferences,
    this.book,
    NarrationSequence? sequence,
  }) : _selected = opened,
       sequence = sequence ?? NarrationSequence(repository);

  final Narration opened;
  final SpeechRepository repository;
  final NarrationSequence sequence;
  final NarrationLoader? load;
  final bool Function(int offset)? available;
  final ListeningPreferences? preferences;
  final ListeningBook? book;

  Narration _selected;
  Narration get selected => _selected;
  int _offset = 0;
  int get offset => _offset;
  int? _requested;
  late bool? _continuous = preferences?.value.autoNext;
  bool _detached = false;
  SpeechState _state = const SpeechState();
  SpeechPassages? _passages;

  bool get translated => book?.isTranslated == true;
  bool get continued => sequence.owns(opened.id, _state.chapterId);
  bool get automatic =>
      !translated && (_continuous ?? (continued && sequence.automatic));
  SpeechAction get action => _state.actionFor(selected);
  bool get active => action != SpeechAction.start;
  SpeechPassages get passages => _passages ??= SpeechPassages(selected.text);
  int get cursor => active
      ? _state.offset ?? (_state.progress * selected.text.length).round()
      : _requested ?? passages.first?.start ?? 0;

  void update(SpeechState state) {
    _state = state;
    if (!continued) return;
    final current = sequence.playing(state.chapterId);
    if (current != null) {
      _select(current, sequence.offsetFor(opened.id, state.chapterId));
    }
  }

  void _select(Narration chapter, int at) {
    if (chapter.id == selected.id && offset == at) return;
    _selected = chapter;
    _offset = at;
    _passages = null;
    _requested = null;
  }

  void detach() => _detached = true;

  Future<void> toggle({SpeechServer? server}) async {
    if (_detached) return;
    final chapter = selected;
    final starting = action == SpeechAction.start;
    final state = _state;
    if (starting) await sequence.disable();
    if (_detached) return;
    await ToggleNarration(repository)(
      server != null && starting ? chapter.using(server) : chapter,
      state,
      offset: _requested,
    );
    if (!starting) return;
    _requested = null;
    if (load != null && (automatic || offset != 0 || chapter.id != opened.id)) {
      unawaited(_bind(chapter, automatic));
    }
  }

  Future<void> _bind(Narration chapter, bool auto, {SpeechState? current}) =>
      sequence.enable(
        chapter.id,
        load!,
        origin: opened.id,
        offset: offset,
        automatic: auto,
        selected: chapter,
        current: current,
      );

  Future<void> setContinuous(bool value) async {
    if (_detached || load == null || translated) return;
    await preferences?.update(autoNext: value);
    _continuous = value;
    if (_detached || !active) return;
    if (value || offset != 0 || selected.id != opened.id) {
      await _bind(selected, value, current: _state);
    } else {
      await sequence.disable();
    }
  }

  bool canJump(int target) =>
      !_detached &&
      target != offset &&
      load != null &&
      available?.call(target) == true;

  Future<void> jump(int target) async {
    if (!canJump(target)) return;
    if (!active) {
      final part = await load!(target);
      if (_detached) return;
      if (part != null &&
          canJump(target) &&
          part.text.trim().isNotEmpty &&
          !active) {
        _select(part, target);
        return;
      }
    } else if (await sequence.jump(
      origin: opened.id,
      after: selected.id,
      direction: target - offset,
      load: load!,
      available: available!,
      automatic: automatic,
      active: () => !_detached,
    )) {
      return;
    }
    if (!_detached) throw PlaybackFailure.unavailable;
  }

  OlderListeningPositions? get _positions {
    final device = repository;
    if (_detached || !_state.hasPosition || !selected.scoped) return null;
    if (_state.phase != SpeechPhase.idle &&
        _state.phase != SpeechPhase.failed) {
      return null;
    }
    return device is OlderListeningPositions ? device : null;
  }

  Future<bool> hasPreviousPosition() async {
    final device = _positions;
    return device != null && await device.hasPreviousPosition(selected);
  }

  /// Restore the idle cursor only. Play still uses its ordinary authorization
  /// flow, and cancelling a choice leaves any requested seek untouched.
  Future<void> recoverPosition(Future<bool> Function() confirm) async {
    final chapter = selected;
    final device = _positions;
    if (device == null) throw PlaybackFailure.stale;
    bool current() => _positions == device && identical(selected, chapter);
    final point = await device.previousPosition(chapter);
    if (!current()) throw PlaybackFailure.stale;
    if (point == null) throw PlaybackFailure.olderMissing;
    if (point.ambiguous) {
      if (!await confirm()) return;
      if (!current() ||
          await device.previousPosition(chapter) != point ||
          !current()) {
        throw PlaybackFailure.stale;
      }
    }
    _requested = point.offset;
  }

  Future<void> seek(int target) async {
    if (_detached) return;
    if (!active) {
      _requested = target;
    } else if (!await repository.seekTo(selected.id, target)) {
      throw PlaybackFailure.stale;
    }
  }

  Future<void> Function()? step(bool forward) {
    if (active) {
      if (!(forward ? _state.canNext : _state.canPrevious)) return null;
      return () => repository.command(
        forward ? SpeechAction.next : SpeechAction.previous,
      );
    }
    final target = passages.neighbor(cursor, forward: forward);
    return target == null ? null : () => seek(target.start);
  }

  Future<void> replaceText({
    required bool useTranslation,
    String? added,
    bool rulesChanged = false,
  }) async {
    if (_detached || book == null) return;
    final at = offset;
    final before = selected;
    final changed = await ChangeNarrationText(book!, sequence)(
      offset: at,
      before: before,
      playback: _state,
      active: () => !_detached && offset == at && before.id == selected.id,
      automatic: _continuous ?? sequence.automatic,
      translated: useTranslation,
      added: added,
      rulesChanged: rulesChanged,
    );
    if (_detached) return;
    if (changed == null) throw PlaybackFailure.stale;
    _select(changed, at);
  }
}
