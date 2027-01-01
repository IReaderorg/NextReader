import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show FlutterError, ValueListenable, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/subtitles.dart';
import 'caption_appearance.dart';
import 'video_document.dart';
import 'video_surface_io.dart'
    if (dart.library.js_interop) 'video_surface_web.dart';

/// Browser focus can move into the decoder while the host window blurs.
/// Guard page actions separately from the iframe's pointer handling.
bool get videoPageFocused {
  final state = WidgetsBinding.instance.lifecycleState;
  return state == AppLifecycleState.resumed ||
      (state == AppLifecycleState.inactive && hasVideoDocumentFocus());
}

typedef PlayerSleep = ({
  int minutes,
  DateTime? deadline,
  bool unconfirmed,
  bool failed,
});

typedef VideoHudTrack = ({String id, String label});

final class VideoHudState {
  const VideoHudState({
    this.positionMs = 0,
    this.durationMs = 0,
    this.bufferedMs = 0,
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.seekable = true,
    this.live = false,
    this.volume = 1.0,
    this.muted = false,
    this.speed = 1.0,
    this.supportsSpeed = false,
    this.qualityLabel = '',
    this.qualities = const [],
    this.selectedQuality = '',
    this.audioTracks = const [],
    this.selectedAudio = '',
    this.skipKind = '',
    this.skipEndMs = 0,
    this.hasError = false,
    this.localCount = 0,
    this.localIndex = 0,
    this.localTitle = '',
    this.hasMedia = false,
    this.hasLocalVideo = false,
    this.videoWidth = 0,
    this.videoHeight = 0,
  });

  final int positionMs;
  final int durationMs;
  final int bufferedMs;
  final bool playing;
  final bool buffering;
  final bool ended;
  final bool seekable;
  final bool live;
  final double volume;
  final bool muted;
  final double speed;
  final bool supportsSpeed;
  final String qualityLabel;
  final List<VideoHudTrack> qualities;
  final String selectedQuality;
  final List<VideoHudTrack> audioTracks;
  final String selectedAudio;
  final String skipKind;
  final int skipEndMs;
  final bool hasError;
  final int localCount;
  final int localIndex;
  final String localTitle;
  final bool hasMedia;
  final bool hasLocalVideo;
  final int videoWidth;
  final int videoHeight;
}

/// Commands only on explicit actions and subtitle batches. Play/pause, seek,
/// timing, captions and video decoding all stay inside the platform view.
class VideoControls {
  Future<void> Function(String)? _send;
  bool _inputActive = false;
  bool get ready => _send != null;
  final _sleep = ValueNotifier<PlayerSleep>((
    minutes: 0,
    deadline: null,
    unconfirmed: false,
    failed: false,
  ));
  ValueListenable<PlayerSleep> get sleep => _sleep;
  Timer? _deadline;
  int _sleepId = 0;

  void setSleep(int minutes) {
    if (!ready || minutes < 0 || minutes > 120) return;
    _deadline?.cancel();
    final id = ++_sleepId;
    final duration = Duration(minutes: minutes);
    final until = minutes == 0 ? null : DateTime.now().add(duration);
    _sleep.value = (
      minutes: minutes,
      deadline: until,
      unconfirmed: false,
      failed: false,
    );
    _deadline = until == null
        ? null
        : Timer(duration, () {
            if (id == _sleepId) _expire();
          });
    _syncSleep();
  }

  // The decoder checks this same deadline on automatic transitions while
  // Flutter is suspended. Only the player session owns a scheduled timer.
  void _syncSleep() {
    final id = _sleepId;
    if (!ready || id == 0) return;
    final value = _sleep.value;
    if (value.deadline != null && _deadline == null) {
      if (value.unconfirmed) _expire();
      return;
    }
    unawaited(
      _command('sleep', [
        id,
        value.deadline?.millisecondsSinceEpoch ?? 0,
      ]).catchError((Object _) {
        if (id == _sleepId && _sleep.value == value) {
          _sleep.value = (
            minutes: value.minutes,
            deadline: value.deadline,
            unconfirmed: false,
            failed: true,
          );
        }
      }),
    );
  }

  void checkSleep() {
    final value = _sleep.value;
    if (value.unconfirmed ||
        _deadline != null && value.deadline?.isAfter(DateTime.now()) == false) {
      _expire();
    }
  }

  void _expire() {
    _deadline?.cancel();
    _deadline = null;
    final value = _sleep.value;
    final id = _sleepId;
    _sleep.value = (
      minutes: value.minutes,
      deadline: value.deadline,
      unconfirmed: true,
      failed: false,
    );
    if (ready) {
      unawaited(
        pause(sleepId: id).catchError((Object _) => _pauseResult(id, false)),
      );
    }
  }

  void _pauseResult(int id, bool paused) {
    if (id != _sleepId || _sleep.value.deadline == null) return;
    _deadline?.cancel();
    _deadline = null;
    final value = _sleep.value;
    _sleep.value = (
      minutes: value.minutes,
      deadline: value.deadline,
      unconfirmed: !paused,
      failed: !paused,
    );
  }

  void disposeSleep() {
    ++_sleepId;
    _deadline?.cancel();
    _sleep.dispose();
  }

  void dispose() {
    disposeSleep();
    // A style command may still be awaiting the native view.
    ++_styleRevision;
    _styling.dispose();
    _trackChanges.dispose();
    _shortSide.dispose();
    _hud.dispose();
  }

  final _hud = ValueNotifier<VideoHudState>(const VideoHudState());
  ValueListenable<VideoHudState> get hudState => _hud;

  CaptionAppearance _appearance = defaultCaptions;
  CaptionAppearance get appearance => _appearance;
  final _styling = ValueNotifier<bool>(false);
  ValueListenable<bool> get styling => _styling;
  final _shortSide = ValueNotifier<double>(0);
  ValueListenable<double> get captionViewport => _shortSide;
  int _styleRevision = 0;
  double _captionInset = 0;

  // A fraction of the actual decoder height, independent of WebView scaling.
  void setCaptionInset(double fraction) {
    if (!fraction.isFinite ||
        fraction < 0 ||
        fraction >= 1 ||
        fraction == _captionInset) {
      return;
    }
    _captionInset = fraction;
    _syncCaptionInset();
  }

  void _syncCaptionInset() {
    unawaited(
      _command('captionInset', _captionInset).catchError((Object _) {}),
    );
  }

  // Seed the first document only. Subsequent attachments reuse the last
  // session choice, even if a preference notification rebuilds the player.
  void initialCaptionStyle(String size, String contrast) {
    if (ready || _styleRevision != 0) return;
    _appearance = (
      size: CaptionSize.values.asNameMap()[size] ?? CaptionSize.standard,
      contrast:
          CaptionContrast.values.asNameMap()[contrast] ??
          CaptionContrast.standard,
    );
  }

  Future<void> styleCaptions(
    CaptionAppearance next, {
    bool restoring = false,
  }) async {
    final send = _send;
    if (send == null) return;
    final revision = ++_styleRevision;
    _styling.value = true;
    try {
      await _command('captionStyle', [next.size.index, next.contrast.index]);
      if (revision == _styleRevision && identical(send, _send)) {
        _appearance = next;
      }
    } catch (_) {
      if (restoring && revision == _styleRevision && identical(send, _send)) {
        _appearance = defaultCaptions;
      }
      rethrow;
    } finally {
      if (revision == _styleRevision) _styling.value = false;
    }
  }

  Future<void> _command(String action, [Object? value]) async {
    final send = _send;
    if (send == null) return;
    await send(jsonEncode({'action': action, 'value': value}));
  }

  final _trackChanges = ValueNotifier<int>(0);
  ValueListenable<int> get trackChanges => _trackChanges;

  int _readId = 0;
  int _remaining = 0;
  List<String> _chunks = [];
  Completer<List<String>>? _awaiting;

  void _readChunk(String message) {
    if (message.startsWith('hud:')) {
      _parseHud(message.substring(4));
      return;
    }
    if (message.startsWith('tracks:')) {
      if (message == 'tracks:$_captionItem:$_playingSequence' &&
          _pending == null) {
        _trackChanges.value++;
      }
      return;
    }
    if (message.startsWith('sleep:')) {
      if (message == 'sleep:$_sleepId:paused') _pauseResult(_sleepId, true);
      if (message == 'sleep:$_sleepId:failed') _pauseResult(_sleepId, false);
      return;
    }
    // Translation commits share the existing text channel, independently
    // of embedded-track reads and playback position samples.
    if (message.startsWith('swap:')) {
      final pending = _swap;
      if (pending != null && !pending.isCompleted) {
        if (message == 'swap:$_swapId:ok') pending.complete(true);
        if (message == 'swap:$_swapId:failed') pending.complete(false);
      }
      return;
    }
    final active = _awaiting;
    if (active == null || active.isCompleted) return;
    final prefix = '$_readId:';
    if (!message.startsWith(prefix)) return;
    final body = message.substring(prefix.length);
    _remaining -= body.length;
    if (body == 'end') {
      active.complete(_chunks);
    } else if (_remaining < 0 ||
        _chunks.length >= 128 ||
        body.length > 131072 ||
        !body.startsWith('[')) {
      active.complete(const []);
    } else {
      _chunks.add(body);
    }
  }

  void cancelText() {
    final pending = _awaiting;
    _awaiting = null;
    _chunks = [];
    if (pending != null && !pending.isCompleted) pending.complete(const []);
  }

  Future<List<String>> embedded(int slot) async {
    if (!ready) return const [];
    cancelText();
    _remaining = 2 * 1024 * 1024;
    final pending = Completer<List<String>>();
    _awaiting = pending;
    try {
      // A detached native view can stall before acknowledging the command.
      // The response, cancellation and deadline must cover that handoff too.
      unawaited(
        _command('embedded', {
          'id': ++_readId,
          'slot': slot,
          'item': _captionItem,
          'sequence': _playingSequence,
        }).catchError((Object error, StackTrace trace) {
          if (!pending.isCompleted) pending.completeError(error, trace);
        }),
      );
      return await pending.future.timeout(
        Duration(seconds: slot < 0 ? 1 : 8),
        onTimeout: () => const [],
      );
    } finally {
      if (identical(_awaiting, pending)) cancelText();
    }
  }

  /// One decoder sample on a preview or handoff action, never on a timer.
  Object? _decodePayload(String raw) => jsonDecode(raw);

  Future<({int positionMs, int durationMs})> playbackWindow() async {
    final chunks = await embedded(-2);
    if (chunks.length == 1 && chunks.single.length <= 24) {
      try {
        if (_decodePayload(chunks.single) case [int position, int duration]
            when position >= 0 &&
                position <= 0xffffffff &&
                duration >= 0 &&
                duration <= 0xffffffff) {
          return (positionMs: position, durationMs: duration);
        }
      } on FormatException {
        // The decoder has no usable timing sample.
      }
    }
    return (positionMs: 0, durationMs: 0);
  }

  Future<int> positionMs() async => (await playbackWindow()).positionMs;

  Future<List<String>> trackNames({bool preferLanguage = false}) async {
    try {
      final result = await embedded(preferLanguage ? -3 : -1);
      if (result.length != 1 || result.single.length > 32768) return const [];
      final tracks = _decodePayload(result.single) as List;
      // Names are positional. Skipping a malformed entry could select a
      // different embedded language or commentary track.
      if (tracks.length > 32 || tracks.any((name) => name is! String)) {
        return const [];
      }
      return List<String>.of(tracks.cast<String>(), growable: false);
    } catch (_) {
      return const [];
    }
  }

  int _sequence = 0;
  int _playingSequence = 0;
  Completer<bool>? _pending;
  Future<void> Function()? _flush;

  /// A decoder can reuse track IDs for the next file or rendition.
  bool Function() captureTrackSession() {
    final send = _send;
    final sequence = _sequence;
    final item = _captionItem;
    return () =>
        send != null &&
        identical(send, _send) &&
        _inputActive &&
        _pending == null &&
        sequence == _sequence &&
        item == _captionItem;
  }

  /// Collect the last decoder sample before the platform view is detached.
  Future<void> flushProgress() async {
    await _flush?.call();
  }

  void _acknowledge(int code) {
    final pending = _pending;
    if (code.abs() == _sequence && pending != null && !pending.isCompleted) {
      pending.complete(code > 0);
    }
  }

  void cancelQuality() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(false);
  }

  /// Keep the previous lease alive until the new decoder can play a frame.
  Future<bool> changeQuality(
    String address,
    String? format,
    bool seekable, {
    bool live = false,
    bool keepTrack = false,
    bool fallback = false,
    bool Function()? current,
  }) async {
    final send = _send;
    if (send == null || _pending != null || current?.call() == false) {
      return false;
    }
    // A cached ticket can arrive before the route that selected it has
    // uncovered the surface. Never issue a switch to an inactive decoder.
    if (!_inputActive && videoPageFocused) {
      final attached = captureTrackSession();
      await WidgetsBinding.instance.endOfFrame;
      if (!attached() || current?.call() == false) return false;
    }
    if (!_inputActive) return false;
    final result = Completer<bool>();
    _pending = result;
    final sequence = ++_sequence;
    var committed = false;
    try {
      // Include a slow platform handoff in the same deadline as decoding.
      unawaited(
        _command('quality', {
          'sequence': sequence,
          'ticket': address,
          'format': format,
          'seekable': seekable,
          'live': live,
          'keepTrack': keepTrack,
          if (fallback) 'fallback': true,
          if (fallback) 'previous': _playingSequence,
        }).catchError((Object _) {
          if (!result.isCompleted) result.complete(false);
        }),
      );
      final changed = await result.future.timeout(
        const Duration(seconds: 23),
        onTimeout: () => false,
      );
      if (!changed || !identical(send, _send) || current?.call() == false) {
        return false;
      }
      // The decoder keeps the previous snapshot until its owner accepts
      // this exact ticket. Progress must stay on the old sequence until then.
      _playingSequence = sequence;
      committed = true;
      unawaited(_command('commitQuality', sequence).catchError((Object _) {}));
      return true;
    } finally {
      if (!committed && identical(send, _send)) {
        await _command('cancelQuality', sequence)
            .timeout(const Duration(seconds: 1), onTimeout: () {})
            .catchError((Object _) {});
      }
      if (identical(_pending, result)) _pending = null;
    }
  }

  void _parseHud(String raw) {
    if (raw.length > 8192) return;
    try {
      final map = _decodePayload(raw);
      if (map is! Map<String, dynamic>) return;
      List<VideoHudTrack> tracks(Object? source) {
        if (source is! List) return const [];
        final out = <VideoHudTrack>[];
        for (final entry in source.take(32)) {
          if (entry is List &&
              entry.length == 2 &&
              entry[0] is String &&
              entry[1] is String) {
            out.add((id: entry[0] as String, label: entry[1] as String));
          }
        }
        return List<VideoHudTrack>.unmodifiable(out);
      }

      int numInt(Object? v, [int fallback = 0]) =>
          v is num && v.isFinite ? v.round() : fallback;
      double numDouble(Object? v, [double fallback = 1]) =>
          v is num && v.isFinite ? v.toDouble() : fallback;

      _hud.value = VideoHudState(
        positionMs: numInt(map['p']).clamp(0, 0x7fffffff),
        durationMs: numInt(map['d']).clamp(0, 0x7fffffff),
        bufferedMs: numInt(map['b']).clamp(0, 0x7fffffff),
        playing: map['pl'] == true,
        buffering: map['bf'] == true,
        ended: map['en'] == true,
        seekable: map['lk'] != false,
        live: map['lv'] == true,
        volume: (numInt(map['v'], 100) / 100.0).clamp(0.0, 1.0),
        muted: map['m'] == true,
        speed: numDouble(map['r'], 1.0).clamp(0.25, 4.0),
        supportsSpeed: map['sr'] == true,
        qualityLabel: map['q'] is String ? map['q'] as String : '',
        qualities: tracks(map['qs']),
        selectedQuality: map['cq'] is String ? map['cq'] as String : '',
        audioTracks: tracks(map['as']),
        selectedAudio: map['ca'] is String ? map['ca'] as String : '',
        skipKind: map['sk'] is String ? map['sk'] as String : '',
        skipEndMs: numInt(map['ske']).clamp(0, 0x7fffffff),
        hasError: map['er'] == true,
        localCount: numInt(map['lf']).clamp(0, 256),
        localIndex: numInt(map['li']).clamp(0, 256),
        localTitle: map['ln'] is String ? map['ln'] as String : '',
        hasMedia: map['hm'] == true,
        hasLocalVideo: map['hm'] == true && map['hv'] == true,
        videoWidth: numInt(map['vw']).clamp(0, 16384),
        videoHeight: numInt(map['vh']).clamp(0, 16384),
      );
    } catch (_) {
      // Ignore malformed telemetry frames.
    }
  }

  Future<void> play() => _command('play');
  Future<void> retryRedirect() => _command('retryRedirect', _playingSequence);
  Future<void> pause({int? sleepId}) => _command('pause', sleepId);
  Future<void> togglePlayback() => _command('toggle');
  Future<void> seekBy(int milliseconds) => _command('seekBy', milliseconds);
  Future<void> seekTo(int milliseconds) => _command('seek', milliseconds);
  Future<void> setVolume(double volume) =>
      _command('setVolume', (volume.clamp(0.0, 1.0) * 100).round());
  int _audioBoost = 100;
  bool _hardwareDecoding = true;
  Future<void> setAudioBoost(int percent) {
    _audioBoost = percent.clamp(100, 200);
    return _command('setAudioBoost', _audioBoost);
  }

  Future<void> setHardwareDecoding(bool enabled) {
    _hardwareDecoding = enabled;
    return _command('setHwDec', _hardwareDecoding);
  }

  Future<void> setMuted(bool muted) => _command('setMuted', muted);
  Future<void> setSpeed(double rate) => _command('setSpeed', rate);
  Future<void> setFit(String mode) => _command('setFit', mode);
  Future<void> setBrightness(double level) =>
      _command('setBrightness', level.clamp(0.25, 1.0));
  Future<void> selectAdaptiveQuality(String id) =>
      _command('selectQuality', id);
  Future<void> selectAdaptiveAudio(String id) => _command('selectAudio', id);
  Future<void> retryPlayback() => _command('retry');
  Future<void> stepLocalFile(int delta) => _command('stepFile', delta);
  Future<void> openLocalPicker() => _command('openFiles');

  int _trackId = 0, _incomingTrack = 0, _captionTrack = 0;
  int _captionItem = 0, _displaySequence = 0;
  int _swapId = 0;
  Completer<bool>? _swap;

  void abortTranslation() {
    final pending = _swap;
    if (pending == null) return;
    _swap = null;
    if (!pending.isCompleted) pending.complete(false);
    unawaited(_command('abortTranslation', _swapId).catchError((Object _) {}));
  }

  void _detachCaptions() {
    abortTranslation();
    _captionTrack = _incomingTrack = 0;
  }

  Future<void> resetCaptions() {
    _detachCaptions();
    return _command('reset', {'item': _captionItem, 'track': ++_trackId});
  }

  Future<void> clearTranslations() =>
      _command('clearTranslations', _captionTrack);

  Future<void> append(
    List<SubtitleCue> cues, {
    bool first = true,
    bool last = true,
  }) async {
    if (first) {
      abortTranslation();
      _incomingTrack = ++_trackId;
    }
    final track = _incomingTrack;
    if (track == 0 || !ready) throw StateError('video.detachedTrack');
    await _command('append', {
      'item': _captionItem,
      'track': track,
      'first': first,
      'last': last,
      'rows': [
        for (final cue in cues) [cue.startMs, cue.endMs, cue.text],
      ],
    });
    if (last && _incomingTrack == track) {
      _captionTrack = track;
      _incomingTrack = 0;
    }
  }

  Future<void> translated(int start, List<String> texts) =>
      _command('translated', [_captionTrack, start, texts]);

  /// An iframe send only queues a message. Publish the local snapshot only
  /// after the decoder acknowledges the complete, track-specific commit.
  Future<bool> replaceTranslation({
    required int count,
    required int completed,
    required int units,
    required bool bilingual,
    required Iterable<({int start, List<String> lines})> batches,
    required bool Function() current,
  }) async {
    final track = _captionTrack;
    if (!ready || track == 0 || _swap != null || !current()) return false;
    final id = ++_swapId;
    final pending = Completer<bool>();
    _swap = pending;
    bool active() =>
        identical(_swap, pending) &&
        track == _captionTrack &&
        ready &&
        current();
    Future<bool> transfer() async {
      await _command('beginTranslation', {
        'id': id,
        'track': track,
        'count': count,
        'completed': completed,
        'units': units,
      });
      var sent = 0;
      for (final batch in batches) {
        if (!active()) return false;
        await _command('stageTranslation', [id, batch.start, batch.lines]);
        // Give the iframe a chance to drain queued batches on long tracks.
        if (++sent % 8 == 0) await Future<void>.delayed(Duration.zero);
      }
      if (!active()) return false;
      await _command('commitTranslation', {'id': id, 'bilingual': bilingual});
      return pending.future;
    }

    try {
      final accepted = await transfer().timeout(
        const Duration(seconds: 20),
        onTimeout: () => false,
      );
      if (!accepted || !active()) return false;
      _swap = null;
      unawaited(_command('confirmTranslation', id).catchError((Object _) {}));
      return true;
    } finally {
      if (identical(_swap, pending)) abortTranslation();
    }
  }

  Future<void> display({
    required bool visible,
    required bool translated,
    required bool bilingual,
    required int delay,
  }) => _command('display', {
    'item': _captionItem,
    'track': _captionTrack,
    'sequence': ++_displaySequence,
    'visible': visible,
    'translated': translated,
    'bilingual': bilingual,
    'delay': delay,
  });
}

class VideoSurface extends StatefulWidget {
  const VideoSurface({
    super.key,
    required this.address,
    this.format,
    this.seekable = true,
    this.live = false,
    this.resumeMs = 0,
    this.httpHeaders = const <String, String>{},
    this.hardwareDecoding = true,
    this.preferWebView = false,
    this.progressPending = false,
    this.onProgress,
    this.theater = false,
    this.hasOptions = false,
    this.nextEpisodeLabel,
    this.markers = const [],
    this.hasCaptions = false,
    this.busy = false,
    this.flutterUi = false,
    this.passThroughPointers = false,
    this.onAction,
    required this.controls,
    required this.onItem,
    required this.onSeek,
    required this.onFailedStream,
    required this.onUnavailable,
  });

  final String? address;
  final String? format;
  final bool seekable;
  final bool live;
  final int resumeMs;
  final Map<String, String> httpHeaders;
  final bool hardwareDecoding;
  final bool preferWebView;
  final bool progressPending;
  final void Function(int positionMs, int durationMs, bool ended)? onProgress;
  final bool theater;
  final bool hasOptions;
  final String? nextEpisodeLabel;
  final List<PlaybackMarker> markers;
  final bool hasCaptions;
  final bool busy;
  final bool flutterUi;
  final bool passThroughPointers;
  final ValueChanged<String>? onAction;
  final VideoControls controls;
  final VoidCallback onItem;
  final ValueChanged<int> onSeek;
  final VoidCallback onFailedStream;
  final VoidCallback onUnavailable;

  @override
  State<VideoSurface> createState() => _VideoSurfaceState();
}

class _VideoSurfaceState extends State<VideoSurface>
    with WidgetsBindingObserver {
  String? _document;
  String? _hlsLibrary;
  PlatformVideoSurface? _platform;
  double? _nextSide;
  late final _documentAddress = widget.address;
  static final _ticket = RegExp(
    r'^http://127\.0\.0\.1:[1-9]\d{0,4}/[0-9a-f]{64}$',
  );
  int _request = 0;
  Completer<void>? _sample;
  bool _onStage = true;
  bool _interactive = true;
  bool _background = false;

  bool get _acceptsInput {
    final state = WidgetsBinding.instance.lifecycleState;
    // Clicking the sandboxed iframe blurs the outer Flutter window. It stays
    // visible and must keep receiving input until a sheet or tab covers it.
    return _interactive &&
        !_background &&
        (state == null ||
            state == AppLifecycleState.resumed ||
            (kIsWeb && state == AppLifecycleState.inactive));
  }

  bool get _canResume =>
      widget.seekable && !widget.live && _ticket.hasMatch(widget.address ?? '');
  bool get _trackable => widget.onProgress != null && _canResume;

  // Both platforms pass the same short tuple. Only accept timing for the
  // acknowledged stream. Late frames from a replacement are discarded.
  void _progress(String message) {
    if (!mounted || message.length > 47) return;
    try {
      if (widget.controls._decodePayload(message)
          case [int stream, int position, int duration, int end, int request]
          when stream >= 0 &&
              stream <= 0xffffffff &&
              position >= 0 &&
              position <= duration &&
              duration >= 0 &&
              duration <= 0xffffffff &&
              (end == 0 || end == 1) &&
              request >= 0 &&
              request <= 0xffffffff) {
        final controls = widget.controls;
        // A zero duration acknowledges a flush with no sample. A real sample
        // from the previous decoder cannot finish this stream's flush.
        if (duration != 0 && stream != controls._playingSequence) return;
        if (request != 0) {
          final sample = _sample;
          if (request != _request || sample == null || sample.isCompleted) {
            return;
          }
          sample.complete();
        }
        if (duration == 0 || controls._pending != null || !_trackable) {
          return;
        }
        widget.onProgress!(position, duration, end == 1);
      }
    } on FormatException {
      // Discard malformed platform messages.
    }
  }

  Future<void> _flushProgress() async {
    final controls = widget.controls;
    if (!mounted ||
        !_trackable ||
        !controls.ready ||
        controls._pending != null) {
      return;
    }
    final pending = _sample;
    if (pending != null) {
      await pending.future;
      return;
    }
    final sample = Completer<void>();
    _sample = sample;
    try {
      await Future.wait<void>([
        controls._command('flush', ++_request),
        sample.future,
      ]).timeout(const Duration(milliseconds: 350));
    } catch (_) {
      // A detached decoder must never block closing the player.
    } finally {
      if (!sample.isCompleted) sample.complete();
      _sample = null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _background =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    // A single decoder can switch between progressive and HLS editions.
    // Local files and single progressive streams never load the HLS asset.
    if (_ticket.hasMatch(_documentAddress ?? '') &&
        (widget.format == 'hls' || widget.hasOptions)) {
      unawaited(_loadHls());
    } else {
      _hlsLibrary = '';
    }
  }

  Future<void> _loadHls() async {
    String library;
    try {
      library = await rootBundle.loadString(
        'lib/third_party/hls.min.js',
        cache: false,
      );
    } on FlutterError {
      // Keep native HLS and the existing fMP4 path on an older asset bundle.
      library = '';
    }
    if (mounted) setState(() => _hlsLibrary = library);
  }

  void _syncView({bool sections = false}) {
    if (!widget.controls.ready) return;
    widget.controls._inputActive = _acceptsInput;
    final sequence = widget.controls._playingSequence;
    unawaited(
      widget.controls
          ._command('view', {
            // Only the confirmed decoder gets its timeline. No transcript, URLs
            // or position reports are needed to drive the inline action.
            if (sections)
              'sections': {
                'sequence': sequence,
                'spans': [
                  if (_canResume &&
                      (sequence != 0 || widget.address == _documentAddress) &&
                      widget.markers.length <= 256)
                    for (final m in widget.markers)
                      if ((m.kind == 'intro' ||
                              m.kind == 'recap' ||
                              m.kind == 'outro') &&
                          m.startMs >= 0 &&
                          m.endMs > m.startMs &&
                          m.endMs <= 0xffffffff)
                        [m.kind, m.startMs, m.endMs],
                ],
              },
            'theater': widget.theater,
            'options': widget.hasOptions,
            'nextEpisodeLabel': widget.live || widget.onAction == null
                ? null
                : widget.nextEpisodeLabel,
            'captions': widget.hasCaptions,
            'busy': widget.busy,
            'active': widget.controls._inputActive,
            'onStage': _onStage && !_background,
            'progress': _trackable,
            if (widget.progressPending && _canResume && sequence != 0)
              'pendingHistory': sequence,
          })
          .catchError((Object _) {}),
    );
  }

  @override
  void didUpdateWidget(VideoSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sections =
        !identical(widget.markers, oldWidget.markers) ||
        widget.address != oldWidget.address ||
        widget.seekable != oldWidget.seekable ||
        widget.live != oldWidget.live;
    if (sections ||
        widget.theater != oldWidget.theater ||
        widget.hasOptions != oldWidget.hasOptions ||
        widget.nextEpisodeLabel != oldWidget.nextEpisodeLabel ||
        (widget.onAction == null) != (oldWidget.onAction == null) ||
        widget.hasCaptions != oldWidget.hasCaptions ||
        widget.busy != oldWidget.busy ||
        widget.progressPending != oldWidget.progressPending ||
        (widget.onProgress == null) != (oldWidget.onProgress == null)) {
      _syncView(sections: sections);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Let playback continue behind a transcript, but never behind another
    // opaque route. A covered view must not receive player shortcuts.
    final onStage = TickerMode.valuesOf(context).enabled;
    final interactive = ModalRoute.isCurrentOf(context) ?? true;
    if (_onStage != onStage || _interactive != interactive) {
      _onStage = onStage;
      _interactive = interactive;
      _syncView();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Cancel pending touches as soon as the player loses input focus.
    // Playback itself keeps the existing background policy.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      _background = state != AppLifecycleState.resumed;
    }
    _syncView();
  }

  @override
  void dispose() {
    widget.controls.cancelQuality();
    final pending = _sample;
    if (pending != null && !pending.isCompleted) pending.complete();
    widget.controls._flush = null;
    widget.controls._acknowledge(-widget.controls._sequence);
    widget.controls._detachCaptions();
    widget.controls.cancelText();
    widget.controls._send = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final side = constraints.biggest.shortestSide;
      final viewport = widget.controls._shortSide;
      if (_nextSide != null) {
        _nextSide = side;
      } else if (side.isFinite && side != viewport.value) {
        _nextSide = side;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final latest = _nextSide;
          _nextSide = null;
          if (mounted &&
              latest != null &&
              latest.isFinite &&
              identical(viewport, widget.controls._shortSide)) {
            viewport.value = latest;
          }
        });
      }
      return _surface(context);
    },
  );

  Widget _surface(BuildContext context) {
    // The document lives for this State. View changes already flow through
    // _syncView, and callbacks read the current widget at delivery time.
    if (_document == null) {
      final decoder = _hlsLibrary;
      if (decoder == null) {
        return const Center(child: CircularProgressIndicator());
      }
      _document = playerDocument(
        context,
        _documentAddress,
        format: widget.format,
        seekable: widget.seekable,
        live: widget.live,
        resumeMs: _canResume ? widget.resumeMs : 0,
        progress: widget.onProgress != null,
        hlsLibrary: decoder,
        flutterUi: widget.flutterUi,
      );
      _hlsLibrary = null;
    }
    final label = context.l10n.videoPlayer;
    final platform = _platform;
    if (platform != null &&
        platform.label == label &&
        platform.passThroughPointers == widget.passThroughPointers) {
      return platform;
    }
    return _platform = _createSurface(label);
  }

  PlatformVideoSurface _createSurface(String label) => PlatformVideoSurface(
    document: _document!,
    address: _documentAddress,
    format: widget.format,
    resumeMs: _canResume ? widget.resumeMs : 0,
    httpHeaders: widget.httpHeaders,
    hardwareDecoding: widget.hardwareDecoding,
    preferWebView: widget.preferWebView,
    label: label,
    passThroughPointers: widget.passThroughPointers,
    onReady: (send) {
      if (!mounted) return;
      widget.controls.cancelQuality();
      widget.controls._detachCaptions();
      widget.controls._captionItem = 0;
      widget.controls._send = send;
      widget.controls._playingSequence = 0;
      widget.controls._flush = _flushProgress;
      final controls = widget.controls;
      final appearance = controls.appearance;
      controls._styleRevision++;
      if (appearance != defaultCaptions) {
        // A fresh document uses system styles until the command succeeds.
        // Keep the preview disabled during that initial handoff.
        unawaited(
          controls
              .styleCaptions(appearance, restoring: true)
              .catchError((Object _) {}),
        );
      } else {
        controls._styling.value = false;
      }
      _syncView(sections: widget.markers.isNotEmpty);
      if (controls._captionInset > 0) controls._syncCaptionInset();
      if (controls._audioBoost != 100) {
        unawaited(
          controls
              .setAudioBoost(controls._audioBoost)
              .catchError((Object _) {}),
        );
      }
      if (!controls._hardwareDecoding) {
        unawaited(
          controls
              .setHardwareDecoding(controls._hardwareDecoding)
              .catchError((Object _) {}),
        );
      }
      controls._syncSleep();
      if (widget.address != null) widget.onItem();
    },
    onAction: (action) {
      if (!mounted) return;
      if (action == 'nextEpisode' &&
          (widget.live ||
              widget.busy ||
              widget.nextEpisodeLabel?.trim().isNotEmpty != true)) {
        return;
      }
      if (!_background && _onStage && _interactive && videoPageFocused) {
        widget.onAction?.call(action);
      }
    },
    onItem: () {
      if (!mounted) return;
      widget.controls._detachCaptions();
      // The document increments the same counter before notifying Flutter.
      // A queued append for the previous local file is already obsolete.
      widget.controls._captionItem++;
      widget.onItem();
    },
    onSeek: (index) {
      if (mounted) widget.onSeek(index);
    },
    onProgress: _progress,
    onText: (message) {
      if (!mounted) return;
      final controls = widget.controls;
      if (message.startsWith('failure:')) {
        if (message == 'failure:${controls._playingSequence}' &&
            controls._pending == null) {
          widget.onFailedStream();
        }
        return;
      }
      controls._readChunk(message);
    },
    onStatus: (code) {
      if (!mounted) return;
      if (code == 0) {
        final controls = widget.controls;
        if (controls._playingSequence == 0 && controls._pending == null) {
          widget.onFailedStream();
        }
      } else {
        widget.controls._acknowledge(code);
      }
    },
    onUnavailable: () {
      if (mounted) widget.onUnavailable();
    },
  );
}
