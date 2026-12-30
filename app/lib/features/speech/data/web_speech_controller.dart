import 'dart:async';

import '../domain/passage.dart';
import '../domain/speech.dart';
import '../domain/speech_feed.dart';
import '../domain/speech_server.dart';
import '../domain/voices.dart';
import 'speech_backend_interface.dart';
import 'web_server_playback.dart';
import 'web_speech_voices.dart';

/// Low-level browser speech synthesis adapter. Separated from
/// [WebSpeechController] so paragraph progression, pause/resume, seek, sleep
/// timer, and chapter transitions can be tested deterministically on the VM.
abstract interface class WebSpeechDriver {
  bool get isSupported;

  Future<WebSpeechVoices> listVoices();

  void speak({
    required String text,
    required double rate,
    required double pitch,
    required DeviceVoice voice,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  });

  void cancel();
}

/// Shared Web Speech and iOS playback controller that steps through a chapter
/// paragraph-by-paragraph via [SpeechPassages] and feeds [SpeechFeed].
final class WebSpeechController implements SpeechBackend, VoiceAudition {
  WebSpeechController(
    this._driver, {
    DateTime Function()? clock,
    this._server,
    this.mergeLimit,
    this.engineId = 'browser',
    this.engineName = 'Browser Speech',
    this.onState,
  }) : _clock = clock ?? DateTime.now;

  final String engineId;
  final String engineName;
  final void Function(SpeechState)? onState;

  final WebSpeechDriver _driver;
  final int Function(bool remote)? mergeLimit;
  int _limit = 0;
  int? _mergedEnd;
  final WebServerPlayback? _server;
  bool _usingServer = false;
  SpeechIssue? _serverIssue;
  final DateTime Function() _clock;
  final _raw = StreamController<SpeechState>.broadcast(sync: true);

  @override
  late final SpeechFeed feed = SpeechFeed(
    Stream.multi((sink) {
      sink.add(_snapshot());
      if (!_disposed && _available == null && _driver.isSupported) {
        unawaited(_loadVoicesAndEmit());
      }
      final sub = _raw.stream.listen(sink.add, onDone: sink.close);
      sink.onCancel = sub.cancel;
    }),
  );

  @override
  Stream<SpeechState> get changes => feed.changes;

  Future<void> _loadVoicesAndEmit() async {
    await _ensureVoicesLoaded();
    _emit();
  }

  Narration? _chapter;
  SpeechPassages? _passages;
  Narration? _queued;
  SpokenRange? _range;
  SpeechPhase _phase = SpeechPhase.idle;
  double _rate = 1;
  double _pitch = 1;
  DeviceVoice? _chosen;
  List<DeviceVoice> _offered = const [];
  WebSpeechVoices? _available;
  Future<WebSpeechVoices>? _loading;
  int _choice = 0;
  Map<String, String> _voices = const {};
  int _minutes = 0;
  DateTime? _sleepDeadline;
  Timer? _sleepTimer;
  String? _error;
  int _generation = 0;
  bool _disposed = false;
  final _resumeOffsets = <String, int>{};

  String _resumeKey(Narration chapter) => chapter.bookId != null
      ? 'book:${chapter.bookId}:${chapter.id}'
      : chapter.id;

  SpeechState _snapshot() {
    final passages = _passages;
    final range = _range;
    double progress = 0;
    var canPrevious = false;
    var canNext = false;
    if (passages != null && range != null) {
      final count = passages.progress(range.start);
      if (count.total > 0) {
        progress = (count.current / count.total).clamp(0.0, 1.0);
      }
      canPrevious = passages.neighbor(range.start, forward: false) != null;
      canNext = passages.neighbor(range.start, forward: true) != null;
    }
    final chapter = _chapter;
    final hasPosition =
        chapter != null && _resumeOffsets.containsKey(_resumeKey(chapter));
    return SpeechState(
      chapterId: chapter?.id,
      phase: _phase,
      progress: progress,
      offset: range?.start,
      mergedEnd: _mergedEnd,
      sleepDeadline: _sleepDeadline,
      voice: _chosen?.id ?? '',
      engine: engineId,
      online: _chosen?.online ?? false,
      voices: _voices,
      rate: _rate,
      pitch: _pitch,
      canPrevious: canPrevious,
      canNext: canNext,
      hasPosition: hasPosition,
      minutes: _minutes,
      error: _error,
      serverIssue: _serverIssue,
      title: chapter?.title ?? '',
    );
  }

  void _emit() {
    if (_disposed || _raw.isClosed) return;
    final generation = _generation;
    final state = _snapshot();
    onState?.call(state);
    // A platform observer can synchronously pause or retire this player.
    if (!_disposed && generation == _generation) _raw.add(state);
  }

  // A listener and the first play may both need the browser's delayed list.
  Future<WebSpeechVoices> _refreshVoices() =>
      _loading ??= _readVoices().whenComplete(() {
        _loading = null;
      });

  Future<WebSpeechVoices> _readVoices() async {
    try {
      final result = await _driver.listVoices();
      _available = result;
      _voices = {for (final v in result.voices) v.id: v.label};
      return result;
    } catch (_) {
      _available = null;
      throw const FormatException(webVoiceUnavailable);
    }
  }

  Future<void> _ensureVoicesLoaded() async {
    if (_available != null || !_driver.isSupported) return;
    try {
      await _refreshVoices();
    } on FormatException {
      // Playback handles an unresolved selection without invoking the driver.
    }
  }

  void _rememberCurrent() {
    final chapter = _chapter;
    final range = _range;
    if (chapter == null || range == null || !chapter.remember) return;
    _resumeOffsets[_resumeKey(chapter)] = range.start;
  }

  // Only the browser utterance may start inside a paragraph. Server and
  // cached audio use the original passage boundaries as their clip keys.
  SpokenRange? _rangeAt(SpeechPassages passages, int offset) {
    final paragraph = passages.atOrNear(offset);
    if (_usingServer ||
        paragraph == null ||
        offset <= paragraph.start ||
        offset >= paragraph.end) {
      return paragraph;
    }
    final text = passages.text;
    var start = offset;
    while (start < paragraph.end && narrationSpace(text.codeUnitAt(start))) {
      start++;
    }
    if (start == paragraph.end) return paragraph;
    if (_lowSurrogate(text.codeUnitAt(start))) {
      final previous = text.codeUnitAt(start - 1);
      if (previous >= 0xd800 && previous <= 0xdbff) start--;
    }
    // Keep absolute UTF-16 offsets. Navigation still uses the containing
    // paragraph, and the next passage replaces this partial range entirely.
    return (start: start, end: paragraph.end);
  }

  static bool _lowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

  void _cancelSleepTimer({bool resetMinutes = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    if (resetMinutes) _minutes = 0;
  }

  void _armSleepTimer(int minutes) {
    _cancelSleepTimer();
    _minutes = minutes;
    if (minutes <= 0) return;
    final duration = Duration(minutes: minutes);
    _sleepDeadline = _clock().add(duration);
    _sleepTimer = Timer(duration, _expireSleep);
  }

  void _expireSleep() {
    _cancelSleepTimer(resetMinutes: true);
    if (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing) {
      _interrupt();
      _phase = SpeechPhase.paused;
      _rememberCurrent();
    }
    _emit();
  }

  // Background timers can be delivered after a platform callback. Never let
  // a retired utterance expire its replacement's timer or consume its queue.
  bool _maySpeak(int generation) {
    if (_disposed || generation != _generation) return false;
    final deadline = _sleepDeadline;
    if (deadline == null || _clock().isBefore(deadline)) return true;
    _expireSleep();
    return false;
  }

  void _interrupt({bool release = false}) {
    final previewing = _preview != null;
    _stopPreview();
    _mergedEnd = null;
    _generation++;
    if (_usingServer) {
      if (release) {
        _server?.release();
      } else {
        _server?.stop();
      }
    } else if (!previewing) {
      _driver.cancel();
    }
  }

  Future<void> _speakRemote(
    Narration chapter,
    SpokenRange range,
    int generation,
  ) async {
    try {
      await _server!.speak(
        chapter,
        range,
        rate: _rate,
        canContinue: () => _maySpeak(generation),
        onStart: () {
          if (!_maySpeak(generation) || _phase == SpeechPhase.speaking) {
            return;
          }
          _phase = SpeechPhase.speaking;
          _emit();
        },
      );
      _advanceAfterCurrent(generation);
    } catch (error) {
      if (generation != _generation) return;
      _interrupt(release: true);
      _phase = SpeechPhase.failed;
      _serverIssue = error is SynthesisFailure
          ? error.issue
          : SpeechIssue.unavailable;
      _queued = null;
      _cancelSleepTimer();
      _emit();
    }
  }

  void _browserFailure(int generation, String code) {
    if (generation != _generation) return;
    _interrupt();
    _phase = SpeechPhase.failed;
    _error = code == webVoiceUnavailable ? code : 'speech.unavailable';
    _available = null;
    _queued = null;
    _cancelSleepTimer();
    _emit();
  }

  Future<void> _speakCurrent() async {
    final chapter = _chapter;
    final passages = _passages;
    final range = _range;
    if (chapter == null || passages == null || range == null) return;
    _stopPreview();
    final clip = passages.clip(range, _limit);
    _mergedEnd = clip.end > range.end ? clip.end : null;
    final generation = ++_generation;
    if (!_usingServer && _available == null) {
      // Back must be able to pause this chapter while the browser finds voices.
      _phase = SpeechPhase.preparing;
      _emit();
      if (!_maySpeak(generation)) return;
      await _ensureVoicesLoaded();
    }
    if (!_maySpeak(generation)) return;
    if (_minutes > 0 && _sleepDeadline == null) {
      _armSleepTimer(_minutes);
    }
    if (_usingServer) {
      _phase = SpeechPhase.preparing;
      _rememberCurrent();
      _emit();
      if (!_maySpeak(generation)) return;
      unawaited(_speakRemote(chapter, clip, generation));
      return;
    }
    final text = passages.text.substring(clip.start, clip.end).trim();
    if (text.isEmpty) {
      _advanceAfterCurrent(generation);
      return;
    }
    if (_lowSurrogate(text.codeUnitAt(0))) {
      _browserFailure(generation, 'speech.unavailable');
      return;
    }
    _rememberCurrent();
    final selected = _chosen ?? _available?.localDefault;
    if (selected == null || _available?.indexOf(selected) == null) {
      _browserFailure(generation, webVoiceUnavailable);
      return;
    }
    _error = null;
    _phase = SpeechPhase.speaking;
    _emit();
    if (!_maySpeak(generation)) return;

    _driver.speak(
      text: text,
      rate: _rate,
      pitch: _pitch,
      voice: selected,
      onStart: () {
        if (!_maySpeak(generation)) return;
        if (_phase != SpeechPhase.speaking) {
          _phase = SpeechPhase.speaking;
          _emit();
        }
      },
      onEnd: () => _advanceAfterCurrent(generation),
      onError: (code) => _browserFailure(generation, code),
    );
  }

  void _advanceAfterCurrent(int generation) {
    if (!_maySpeak(generation)) return;
    final passages = _passages;
    final range = _range;
    if (passages != null && range != null) {
      final end = _mergedEnd;
      _mergedEnd = null;
      final next = passages.neighbor(
        end == null ? range.start : end - 1,
        forward: true,
      );
      if (next != null) {
        _range = next;
        unawaited(_speakCurrent());
        return;
      }
    }
    final queued = _queued;
    if (queued != null) {
      final nextPassages = SpeechPassages(queued.text);
      final first = nextPassages.first;
      if (first != null) {
        if (_chapter != null) _resumeOffsets.remove(_resumeKey(_chapter!));
        _chapter = queued;
        _passages = nextPassages;
        _queued = null;
        _range = first;
        unawaited(_speakCurrent());
        return;
      }
    }
    if (_chapter != null) _resumeOffsets.remove(_resumeKey(_chapter!));
    // Retire the final utterance just as Stop does for interrupted speech.
    _generation++;
    _finishChapter();
    if (_usingServer) _server?.release();
    _cancelSleepTimer();
    _emit();
  }

  void _finishChapter() {
    _queued = null;
    _range = null;
    _phase = SpeechPhase.idle;
    // The browser controller outlives the player. Private listening has no
    // idle bookmark to manage, so retire both references to the chapter.
    if (_chapter?.remember == false) {
      _chapter = null;
      _passages = null;
    }
  }

  @override
  Future<void> play(Narration chapter, {int? offset}) async {
    if (_disposed) return;
    final passages = SpeechPassages(chapter.text);
    final first = passages.first;
    if (first == null) {
      throw ArgumentError('Empty chapter');
    }
    // A retry can reuse the failed utterance in this session even when
    // private listening forbids writing a resume position.
    final retry =
        !chapter.remember &&
            _phase == SpeechPhase.failed &&
            !_usingServer &&
            identical(_chapter, chapter)
        ? _range?.start
        : null;
    _interrupt(release: true);
    _usingServer = chapter.server != null;
    _limit = chapter.server?.offline == true
        ? 0
        : (mergeLimit?.call(_usingServer) ?? 0).clamp(0, 300);
    _chapter = chapter;
    _passages = passages;
    _queued = null;
    _range = null;
    _error = null;
    _serverIssue = null;
    if (_usingServer ? _server == null : !_driver.isSupported) {
      _phase = SpeechPhase.failed;
      if (_usingServer) {
        _serverIssue = SpeechIssue.unavailable;
      } else {
        _error = 'speech.unavailable';
      }
      _emit();
      return;
    }
    if (_usingServer) _server!.start(chapter);
    final targetOffset =
        offset ??
        retry ??
        (chapter.remember ? _resumeOffsets[_resumeKey(chapter)] : null);
    _range = targetOffset != null
        ? _rangeAt(passages, targetOffset) ?? first
        : first;
    await _speakCurrent();
  }

  // Idle and failed sessions keep an ID for resume or retry. A delayed
  // control for that ID must not overwrite the saved passage or queue.
  bool get _active =>
      !_disposed && _phase != SpeechPhase.idle && _phase != SpeechPhase.failed;

  @override
  Future<bool> seekTo(String id, int offset) async {
    final chapter = _chapter;
    final passages = _passages;
    if (!_active || chapter == null || passages == null || chapter.id != id) {
      return false;
    }
    final target = _rangeAt(passages, offset);
    if (target == null) return false;
    _range = target;
    _rememberCurrent();
    if (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing) {
      await _speakCurrent();
    } else {
      _emit();
    }
    return true;
  }

  @override
  Future<void> enqueue(String afterId, Narration? chapter) async {
    if (!_active || _chapter?.id != afterId) return;
    if (_usingServer && _server?.stage(afterId, chapter) != true) return;
    _queued = chapter;
  }

  @override
  Future<bool> switchChapter(String afterId, Narration chapter) async {
    if (!_active || _chapter?.id != afterId) return false;
    final passages = SpeechPassages(chapter.text);
    final first = passages.first;
    if (first == null) return false;
    if (_usingServer && _server?.switchChapter(afterId, chapter) != true) {
      return false;
    }
    final wasSpeaking =
        _phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing;
    _interrupt();
    _chapter = chapter;
    _passages = passages;
    _queued = null;
    _range = first;
    _error = null;
    if (wasSpeaking) {
      await _speakCurrent();
    } else {
      _rememberCurrent();
      _emit();
    }
    return true;
  }

  @override
  Future<void> command(SpeechAction action) async {
    if (_disposed) return;
    switch (action) {
      case SpeechAction.pause:
        if (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing) {
          _interrupt();
          _phase = SpeechPhase.paused;
          _rememberCurrent();
          _emit();
        }
      case SpeechAction.resume:
        if (_chapter != null &&
            _range != null &&
            _phase == SpeechPhase.paused) {
          await _speakCurrent();
        }
      case SpeechAction.stop:
        ++_choice; // Retire any voice still awaiting browser enumeration.
        _interrupt(release: true);
        _cancelSleepTimer();
        _rememberCurrent();
        _finishChapter();
        _error = null;
        _serverIssue = null;
        _emit();
      case SpeechAction.previous:
        if (!_active) return;
        final passages = _passages;
        final range = _range;
        if (passages == null || range == null) return;
        final prev = passages.neighbor(range.start, forward: false);
        if (prev == null) return;
        _range = prev;
        _rememberCurrent();
        if (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing) {
          await _speakCurrent();
        } else {
          _emit();
        }
      case SpeechAction.next:
        if (!_active) return;
        final passages = _passages;
        final range = _range;
        if (passages == null || range == null) return;
        final next = passages.neighbor(range.start, forward: true);
        if (next == null) return;
        _range = next;
        _rememberCurrent();
        if (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing) {
          await _speakCurrent();
        } else {
          _emit();
        }
      case SpeechAction.clearResume:
        final chapter = _chapter;
        if (chapter != null) {
          _resumeOffsets.remove(_resumeKey(chapter));
          _emit();
        }
      case SpeechAction.start:
        if (_chapter != null && !_usingServer) {
          await play(_chapter!);
        }
    }
  }

  @override
  Future<void> configure({
    double? rate,
    double? pitch,
    String? voice,
    int? minutes,
  }) async {
    if (_disposed) return;
    var restartVoice = false;
    // A generic preference is never consent for an online device voice.
    if (voice != null && !_usingServer) {
      final choice = ++_choice;
      final selected = voice.isEmpty
          ? null
          : (await _refreshVoices()).local(voice);
      if (choice != _choice || _usingServer) return;
      if (voice.isNotEmpty && selected == null) {
        throw const FormatException(webVoiceUnavailable);
      }
      restartVoice = _chosen?.id != selected?.id;
      _chosen = selected;
    }
    if (rate != null) {
      final next = rate.clamp(0.5, 2.0).toDouble();
      if (next != _rate) {
        _rate = next;
        restartVoice = true;
      }
    }
    if (pitch != null && !_usingServer) {
      final next = pitch.clamp(0.5, 2.0).toDouble();
      if (next != _pitch) {
        _pitch = next;
        restartVoice = true;
      }
    }
    if (minutes != null) {
      _armSleepTimer(minutes);
    }
    if (restartVoice &&
        (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing)) {
      await _speakCurrent();
    } else {
      _emit();
    }
  }

  @override
  Future<VoiceCatalog> voiceCatalog(String engine) async {
    if (_disposed) throw const FormatException(webVoiceUnavailable);
    final choice = ++_choice;
    final voices = _driver.isSupported
        ? (await _refreshVoices()).voices
        : const <DeviceVoice>[];
    if (choice != _choice) throw const FormatException(webVoiceUnavailable);
    _offered = List<DeviceVoice>.unmodifiable(voices);
    return VoiceCatalog(
      engines: {engineId: engineName},
      engine: engineId,
      voices: _offered,
      canInstall: false,
    );
  }

  // Samples do not create narrations, change the selected voice or update
  // progress. Never let a delayed preview callback affect a newer utterance.
  String? _previewId;
  Completer<bool>? _preview;
  Timer? _previewLimit;

  void _endPreview(
    Completer<bool> pending, {
    bool cancelled = false,
    bool error = false,
  }) {
    if (!identical(_preview, pending)) return;
    _preview = null;
    _previewId = null;
    _previewLimit?.cancel();
    _previewLimit = null;
    if (cancelled) _driver.cancel();
    if (error) {
      pending.completeError(const FormatException(webVoiceUnavailable));
    } else {
      pending.complete(!cancelled);
    }
  }

  void _stopPreview() {
    final active = _preview;
    if (active != null) _endPreview(active, cancelled: true);
  }

  @override
  Future<void> cancelVoicePreview(String requestId) async {
    if (_previewId == requestId) _stopPreview();
  }

  @override
  Future<bool> previewVoice({
    required String requestId,
    required String engine,
    required DeviceVoice voice,
    required String text,
  }) {
    if (_disposed ||
        _raw.isClosed ||
        _preview != null ||
        (_phase != SpeechPhase.idle && _phase != SpeechPhase.failed) ||
        requestId.isEmpty ||
        requestId.length > 96 ||
        RegExp(r'[^A-Za-z0-9._:-]').hasMatch(requestId) ||
        engine != engineId ||
        !_driver.isSupported ||
        !voice.installed ||
        text.length > 500 ||
        text.trim().isEmpty ||
        !_offered.any((item) => identical(item, voice)) ||
        _available?.indexOf(voice) == null) {
      return Future.error(const FormatException(webVoiceUnavailable));
    }
    final pending = Completer<bool>();
    _previewId = requestId;
    _preview = pending;
    _previewLimit = Timer(const Duration(seconds: 60), () {
      _endPreview(pending, cancelled: true, error: true);
    });
    try {
      // The driver resolves an exact fresh voice synchronously. Stay in
      // the gesture that the user initiated, including on mobile browsers.
      _driver.speak(
        text: text,
        rate: _rate,
        pitch: _pitch,
        voice: voice,
        onStart: () {},
        onEnd: () => _endPreview(pending),
        onError: (_) => _endPreview(pending, error: true),
      );
    } catch (_) {
      _endPreview(pending, cancelled: true, error: true);
    }
    return pending.future;
  }

  @override
  Future<void> chooseVoice(String engine, DeviceVoice voice) async {
    _stopPreview();
    if (_disposed ||
        engine != engineId ||
        !voice.installed ||
        !_driver.isSupported ||
        !_offered.any((item) => identical(item, voice))) {
      throw const FormatException(webVoiceUnavailable);
    }
    final choice = ++_choice;
    final chapter = _chapter;
    final current = await _refreshVoices();
    if (choice != _choice ||
        !identical(chapter, _chapter) ||
        current.indexOf(voice) == null) {
      throw const FormatException(webVoiceUnavailable);
    }
    // Only the picker calls chooseVoice after its online confirmation.
    _chosen = voice;
    if (!_usingServer &&
        (_phase == SpeechPhase.speaking || _phase == SpeechPhase.preparing)) {
      await _speakCurrent();
    } else {
      _emit();
    }
  }

  @override
  Future<void> installVoices(String engine) async {
    throw UnsupportedError('Open your system speech settings to add voices.');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _choice++;
    _interrupt(release: true);
    _cancelSleepTimer();
    _finishChapter();
    _chapter = null;
    _passages = null;
    _resumeOffsets.clear();
    await _server?.dispose();
    await _raw.close();
  }
}
