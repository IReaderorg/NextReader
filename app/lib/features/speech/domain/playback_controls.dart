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
    this.allowLocal,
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
  final bool Function()? allowLocal;

  Narration _selected;
  Narration get selected => _selected;
  int _offset = 0;
  int get offset => _offset;
  int? _requested;
  bool? _continuous;
  bool _detached = false;
  SpeechState _state = const SpeechState();
  SpeechPassages? _passages;

  bool get translated => book?.isTranslated == true;
  bool get continued => sequence.owns(opened.id, _state.chapterId);
  // The narration sequence uses identity to revoke only this player's queue.
  late final bool Function() _localGate = _canQueueLocally;

  bool _canQueueLocally() =>
      !_detached &&
      repository is LocalSpeechQueue &&
      book?.saved != null &&
      book?.remember == true &&
      !_state.online &&
      allowLocal?.call() == true;
  bool get canContinue => load != null && (!translated || _localGate());
  bool get automatic =>
      canContinue &&
      (!translated || !continued || !sequence.loadFailed) &&
      (preferences?.value.autoNext ??
          _continuous ??
          (continued && sequence.automatic));
  SpeechAction get action => _state.actionFor(selected);
  bool get active => action != SpeechAction.start;
  bool get stopAtChapterEnd =>
      !_detached && active && continued && sequence.stopsAfter(selected.id);
  bool get canStopAtChapterEnd =>
      !_detached &&
      active &&
      continued &&
      canContinue &&
      sequence.canStopAfter(selected.id) &&
      (stopAtChapterEnd || available?.call(offset + 1) != false);
  SpeechPassages get passages => _passages ??= SpeechPassages(selected.text);
  int get cursor => active
      ? _state.offset ?? (_state.progress * selected.text.length).round()
      : _requested ?? passages.first?.start ?? 0;

  void update(SpeechState state) {
    _state = state;
    if (!continued) return;
    final current = sequence.playing(state.chapterId);
    if (current != null) {
      final at = sequence.offsetFor(opened.id, state.chapterId);
      if (book?.follow(current, at) != false) _select(current, at);
    }
  }

  void _select(Narration chapter, int at) {
    if (chapter.id == selected.id && offset == at) return;
    final source = book;
    if (source != null) source.catalog.pin(source.index + at);
    _selected = chapter;
    _offset = at;
    _passages = null;
    _requested = null;
  }

  void revokeLocal() => sequence.revokeLocal(_localGate);

  void detach() {
    _detached = true;
    revokeLocal();
  }

  Future<void> toggle({
    SpeechServer? server,
    bool Function()? permitted,
    void Function()? onStartDispatch,
  }) async {
    if (_detached || permitted?.call() == false) return;
    final chapter = selected;
    final starting = action == SpeechAction.start;
    final state = _state;
    if (starting) await sequence.disable();
    if (_detached || permitted?.call() == false || selected.id != chapter.id) {
      return;
    }
    if (starting) onStartDispatch?.call();
    await ToggleNarration(repository)(
      server != null && starting ? chapter.using(server) : chapter,
      state,
      offset: _requested,
    );
    if (!starting || _detached || permitted?.call() == false) return;
    _requested = null;
    if (load != null && (automatic || offset != 0 || chapter.id != opened.id)) {
      unawaited(_bind(chapter, automatic));
    }
  }

  Future<Narration?> _localNext(int target) async {
    final source = book!;
    final playing = sequence.playing(sequence.latest?.chapterId);
    if (playing == null ||
        !_localGate() ||
        !source.follow(playing, target - 1)) {
      throw PlaybackFailure.stale;
    }
    final index = source.index + target;
    if (index < 0 || index >= source.chapterCount) return null;
    final next = await source.translatedJump(
      target,
      current: () =>
          sequence.ownsLocal(_localGate) &&
          _localGate() &&
          sequence.latest?.chapterId == playing.id,
    );
    if (next == null) throw const MissingListeningTranslation();
    return next.narration;
  }

  Future<void> _bind(
    Narration chapter,
    bool auto, {
    SpeechState? current,
    bool releaseStop = false,
  }) {
    final local = auto && chapter.translated;
    return sequence.enable(
      chapter.id,
      local ? _localNext : load!,
      origin: opened.id,
      offset: offset,
      automatic: auto,
      selected: chapter,
      current: current,
      localAllowed: local ? _localGate : null,
      releaseStop: releaseStop,
    );
  }

  Future<void> setStopAtChapterEnd(
    bool enabled, {
    bool Function()? permitted,
  }) async {
    if (permitted?.call() == false ||
        !canStopAtChapterEnd ||
        enabled == stopAtChapterEnd) {
      return;
    }
    if (enabled) {
      if (!await sequence.stopAfter(selected.id)) throw PlaybackFailure.stale;
    } else {
      // Re-arm through the current player's ordinary loader and grants, using
      // the latest auto-next choice. Do not retain a detached player's gate.
      await _bind(selected, automatic, current: _state, releaseStop: true);
    }
  }

  Future<void> setContinuous(bool value, {bool Function()? permitted}) async {
    if (_detached ||
        load == null ||
        (value && !canContinue) ||
        permitted?.call() == false) {
      return;
    }
    final before = selected;
    if (!value) revokeLocal();
    await preferences?.update(autoNext: value);
    _continuous = value;
    if (_detached ||
        !active ||
        (value && !canContinue) ||
        permitted?.call() == false ||
        selected.id != before.id) {
      return;
    }
    if (value || offset != 0 || selected.id != opened.id || stopAtChapterEnd) {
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

  Future<void> jump(int target, {bool Function()? permitted}) async {
    if (!canJump(target)) return;
    final before = selected;
    final at = offset;
    final playing = active;
    bool current() =>
        !_detached &&
        permitted?.call() != false &&
        offset == at &&
        selected.id == before.id &&
        active == playing;
    if (!current()) return;
    if (translated) {
      final source = book!;
      final next = await source.translatedJump(target, current: current);
      if (!current()) throw PlaybackFailure.stale;
      if (next == null) throw const MissingListeningTranslation();
      if (playing) {
        final accepted = await sequence.replace(
          origin: opened.id,
          after: before.id,
          target: next.narration,
          offset: target,
          load: load!,
          automatic: false,
          active: current,
          onAccepted: () => source.activate(next),
        );
        if (!accepted) throw PlaybackFailure.stale;
      } else {
        source.activate(next);
      }
      if (!_detached) _select(next.narration, target);
      if (playing && automatic && permitted?.call() != false) {
        await _bind(next.narration, true);
      }
      return;
    }
    if (!playing) {
      final part = await load!(target);
      if (!current()) return;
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
      active: current,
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
    bool Function()? permitted,
  }) async {
    if (_detached || book == null) return;
    final at = offset;
    final before = selected;
    final playing = active;
    final changed = await ChangeNarrationText(book!, sequence)(
      offset: at,
      before: before,
      playback: _state,
      active: () =>
          !_detached &&
          permitted?.call() != false &&
          offset == at &&
          before.id == selected.id &&
          active == playing,
      automatic:
          preferences?.value.autoNext ?? _continuous ?? sequence.automatic,
      translated: useTranslation,
      added: added,
      rulesChanged: rulesChanged,
    );
    if (_detached) return;
    if (changed == null) throw PlaybackFailure.stale;
    _select(changed, at);
    if (playing && translated && automatic && permitted?.call() != false) {
      await _bind(changed, true);
    }
  }
}
