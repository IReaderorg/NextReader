import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'native_media_codec.dart';

/// Native libmpv/FFmpeg video surface backed by `media_kit` + `media_kit_video`.
///
/// Speaks the exact same JSON command & `hud:{...}` telemetry protocol as the
/// WebView decoder so `MxVideoPlayerShell`, `SubtitleControls`, watch history,
/// sleep timer, skip markers, and auto-fallback work identically while
/// unlocking MKV, 4K HEVC 10-bit, Dolby/DTS/EAC3 audio, multi-audio tracks,
/// and embedded ASS/PGS subtitles across Android, Windows, macOS, iOS & Linux.
class NativeMediaSurface extends StatefulWidget {
  const NativeMediaSurface({
    super.key,
    required this.address,
    required this.label,
    required this.onReady,
    required this.onItem,
    required this.onSeek,
    required this.onProgress,
    required this.onText,
    required this.onStatus,
    required this.onUnavailable,
    this.format,
    this.resumeMs = 0,
    this.httpHeaders = const <String, String>{},
    this.hardwareDecoding = true,
    this.passThroughPointers = false,
  });

  final String address;
  final String? format;
  final String label;
  final int resumeMs;
  final Map<String, String> httpHeaders;
  final bool hardwareDecoding;
  final bool passThroughPointers;
  final ValueChanged<Future<void> Function(String)> onReady;
  final VoidCallback onItem;
  final ValueChanged<int> onSeek;
  final ValueChanged<String> onProgress;
  final ValueChanged<String> onText;
  final ValueChanged<int> onStatus;
  final VoidCallback onUnavailable;

  @override
  State<NativeMediaSurface> createState() => _NativeMediaSurfaceState();
}

typedef _Cue = ({int startMs, int endMs, String text});
typedef _Section = ({String kind, int startMs, int endMs});

class _NativeMediaSurfaceState extends State<NativeMediaSurface> {
  late final Player _player;
  late final VideoController _controller;
  final _subs = <StreamSubscription<dynamic>>[];

  BoxFit _fit = BoxFit.contain;
  double _brightness = 1.0;
  double _lastVolume = 100.0;
  int _audioBoost = 100;
  bool _muted = false;
  bool _hasMedia = false;
  bool _hasError = false;
  bool _seekedResume = false;
  bool _failureReported = false;
  int _openGeneration = 0;
  int _playingSequence = 0;
  int _pendingSequence = 0;
  int _lastProgressSentAt = 0;
  int _lastHudSentAt = 0;
  Timer? _errorTimer;
  String _currentAddress = '';
  String? _currentFormat;
  Map<String, String> _currentHeaders = const <String, String>{};
  String _activeAddress = '';
  String? _activeFormat;
  Map<String, String> _activeHeaders = const <String, String>{};

  // Custom subtitle overlay cues (for provider tracks & live translations).
  final List<_Cue> _cues = [];
  final Map<int, String> _translated = {};
  int? _stagedSwapId;
  final Map<int, String> _stagedTranslated = {};
  bool _bilingual = false;
  int _captionDelayMs = 0;
  double _captionInset = 0.0;
  int _captionSize = 1; // 0 compact, 1 standard, 2 large
  int _captionContrast = 1;
  String _activeCaption = '';
  int _activeCueIndex = -1;

  // Intro / Recap / Outro markers synced via `view` command.
  List<_Section> _sections = const [];
  bool _trackProgress = false;

  @override
  void initState() {
    super.initState();
    _currentAddress = widget.address;
    _currentFormat = widget.format;
    _currentHeaders = widget.httpHeaders;
    _activeAddress = widget.address;
    _activeFormat = widget.format;
    _activeHeaders = widget.httpHeaders;
    _player = Player(
      configuration: const PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
    );
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: widget.hardwareDecoding,
      ),
    );
    unawaited(_configureNativeProperties(hwDec: widget.hardwareDecoding));
    _attachStreams();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onReady(_handleCommand);
      unawaited(
        _openMedia(
          _currentAddress,
          format: _currentFormat,
          resumeMs: widget.resumeMs,
          headers: _currentHeaders,
        ),
      );
    });
  }

  Future<void> _configureNativeProperties({required bool hwDec}) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('volume-max', '200');
      await platform.setProperty('hwdec', hwDec ? 'auto-safe' : 'no');
    } catch (_) {}
  }

  double _effectiveVolume() =>
      _muted ? 0.0 : (_lastVolume * (_audioBoost / 100.0)).clamp(0.0, 200.0);

  void _markMediaReady() {
    _errorTimer?.cancel();
    _errorTimer = null;
    if (_hasMedia && !_hasError && _pendingSequence == 0) return;
    _hasMedia = true;
    _hasError = false;
    _failureReported = false;
    _completePendingQuality(true);
  }

  void _reportFailure(int generation) {
    if (!mounted || generation != _openGeneration) return;
    if (_hasMedia && _player.state.playing) return;
    _hasError = true;
    if (_pendingSequence != 0) {
      _completePendingQuality(false);
    } else if (!_failureReported) {
      _failureReported = true;
      widget.onText('failure:$_playingSequence');
    }
    _emitHud();
  }

  void _attachStreams() {
    _subs.add(
      _player.stream.position.listen((pos) {
        if (!mounted) return;
        final posMs = pos.inMilliseconds;
        if (posMs > 0) _markMediaReady();
        _updateCaptionFor(posMs);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - _lastHudSentAt >= 250) {
          _lastHudSentAt = now;
          _emitHud();
        }
        if (_trackProgress && now - _lastProgressSentAt >= 2000) {
          _lastProgressSentAt = now;
          _emitProgress();
        }
      }),
    );
    _subs.add(
      _player.stream.duration.listen((dur) {
        if (!mounted) return;
        if (!_seekedResume && widget.resumeMs > 0 && dur.inMilliseconds > 0) {
          _seekedResume = true;
          unawaited(_player.seek(Duration(milliseconds: widget.resumeMs)));
        }
        if (dur.inMilliseconds > 0) {
          _markMediaReady();
        }
        _emitHud();
      }),
    );
    _subs.add(
      _player.stream.playing.listen((playing) {
        if (!mounted) return;
        if (playing &&
            (_player.state.duration.inMilliseconds > 0 ||
                (_player.state.width ?? 0) > 0)) {
          _markMediaReady();
        }
        _emitHud();
      }),
    );
    _subs.add(
      _player.stream.buffering.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.buffer.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.completed.listen((ended) {
        if (!mounted) return;
        if (ended && _trackProgress) _emitProgress(force: true);
        _emitHud();
      }),
    );
    _subs.add(
      _player.stream.rate.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.volume.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.tracks.listen((_) {
        if (!mounted) return;
        widget.onText('tracks:0:$_playingSequence');
        _emitHud();
      }),
    );
    _subs.add(
      _player.stream.track.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.width.listen((w) {
        if (!mounted) return;
        if ((w ?? 0) > 0) _markMediaReady();
        _emitHud();
      }),
    );
    _subs.add(
      _player.stream.height.listen((_) {
        if (mounted) _emitHud();
      }),
    );
    _subs.add(
      _player.stream.error.listen((err) {
        if (!mounted || err.isEmpty) return;
        // Ignore recoverable libmpv log errors while playback is already running.
        if (_hasMedia && _player.state.playing) return;
        final gen = _openGeneration;
        final delay = isFatalNativeMediaError(err)
            ? const Duration(milliseconds: 250)
            : const Duration(milliseconds: 2500);
        _errorTimer?.cancel();
        _errorTimer = Timer(delay, () => _reportFailure(gen));
      }),
    );
  }

  void _completePendingQuality(bool ok) {
    final seq = _pendingSequence;
    if (seq == 0) return;
    _pendingSequence = 0;
    widget.onStatus(ok ? seq : -seq);
  }

  Future<void> _openMedia(
    String rawAddress, {
    String? format,
    int resumeMs = 0,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final gen = ++_openGeneration;
    _errorTimer?.cancel();
    _errorTimer = null;
    _hasMedia = false;
    _hasError = false;
    _failureReported = false;
    _seekedResume = resumeMs <= 0;
    final resolvedUrl = resolveNativeMediaUrl(rawAddress, format: format);
    try {
      await _player.open(
        Media(resolvedUrl, httpHeaders: headers.isEmpty ? null : headers),
        play: true,
      );
    } catch (_) {
      _reportFailure(gen);
    }
  }

  void _emitProgress({bool force = false, int requestId = 0}) {
    final dur = _player.state.duration.inMilliseconds.clamp(0, 0xffffffff);
    final pos = _player.state.position.inMilliseconds.clamp(0, dur);
    if (!force && requestId == 0 && dur <= 0) return;
    final ended = _player.state.completed ? 1 : 0;
    widget.onProgress(
      encodeNativeJson([
        _playingSequence,
        dur == 0 ? 0 : pos,
        dur,
        ended,
        requestId,
      ]),
    );
  }

  void _emitHud() {
    if (!mounted) return;
    final st = _player.state;
    final posMs = st.position.inMilliseconds.clamp(0, 0x7fffffff);
    final durMs = st.duration.inMilliseconds.clamp(0, 0x7fffffff);
    final bufMs = st.buffer.inMilliseconds.clamp(0, 0x7fffffff);
    String skipKind = '';
    int skipEndMs = 0;
    for (final sec in _sections) {
      if (posMs >= sec.startMs && posMs < sec.endMs) {
        skipKind = sec.kind;
        skipEndMs = sec.endMs;
        break;
      }
    }
    final audioTracks = [
      for (final t in st.tracks.audio)
        if (t.id != 'auto' && t.id != 'no')
          [
            t.id,
            [
              if ((t.title ?? '').trim().isNotEmpty) t.title!.trim(),
              if ((t.language ?? '').trim().isNotEmpty) t.language!.trim(),
            ].join(' · ').ifEmpty('Audio ${t.id}'),
          ],
    ];
    final videoTracks = [
      for (final t in st.tracks.video)
        if (t.id != 'auto' && t.id != 'no')
          [
            t.id,
            t.h != null && t.h! > 0
                ? '${t.h}p'
                : (t.title ?? '').trim().ifEmpty('Video ${t.id}'),
          ],
    ];
    final activeH = st.track.video.h;
    final videoW = st.width ?? st.track.video.w ?? 0;
    final videoH = st.height ?? st.track.video.h ?? 0;
    final payload = encodeNativeJson({
      'p': posMs,
      'd': durMs,
      'b': bufMs,
      'pl': st.playing,
      'bf': st.buffering,
      'en': st.completed,
      'lk': durMs > 0,
      'lv': false,
      'v': _muted ? 0 : _lastVolume.round().clamp(0, 100),
      'm': _muted,
      'r': st.rate,
      'sr': true,
      'q': activeH != null && activeH > 0 ? '${activeH}p' : '',
      'qs': videoTracks,
      'cq': st.track.video.id,
      'as': audioTracks,
      'ca': st.track.audio.id,
      'sk': skipKind,
      'ske': skipEndMs,
      'er': _hasError,
      'hm': _hasMedia || st.playing || durMs > 0,
      'hv': true,
      'vw': videoW > 0 ? videoW : 0,
      'vh': videoH > 0 ? videoH : 0,
    });
    widget.onText('hud:$payload');
  }

  void _updateCaptionFor(int posMs) {
    if (_cues.isEmpty) {
      if (_activeCaption.isNotEmpty) {
        setState(() {
          _activeCaption = '';
          _activeCueIndex = -1;
        });
      }
      return;
    }
    final adjusted = posMs - _captionDelayMs;
    var foundIndex = -1;
    for (var i = 0; i < _cues.length; i++) {
      final c = _cues[i];
      if (adjusted >= c.startMs && adjusted <= c.endMs) {
        foundIndex = i;
        break;
      }
    }
    if (foundIndex == _activeCueIndex) return;
    _activeCueIndex = foundIndex;
    String next = '';
    if (foundIndex >= 0) {
      final orig = _cues[foundIndex].text;
      final tr = _translated[foundIndex];
      next = tr == null
          ? orig
          : _bilingual
          ? '$orig\n$tr'
          : tr;
    }
    if (next != _activeCaption && mounted) {
      setState(() => _activeCaption = next);
    }
  }

  Future<void> _handleCommand(String raw) async {
    if (!mounted) return;
    final decoded = decodeNativeCommand(raw);
    if (decoded == null) return;
    final action = decoded['action'] as String?;
    final value = decoded['value'];
    switch (action) {
      case 'play':
        await _player.play();
      case 'pause':
        await _player.pause();
        if (value is int) widget.onText('sleep:$value:paused');
      case 'toggle':
        await _player.playOrPause();
      case 'seek':
        if (value is num) {
          await _player.seek(
            Duration(milliseconds: value.round().clamp(0, 0x7fffffff)),
          );
        }
      case 'seekBy':
        if (value is num) {
          final target = (_player.state.position.inMilliseconds + value.round())
              .clamp(
                0,
                _player.state.duration.inMilliseconds.clamp(0, 0x7fffffff),
              );
          await _player.seek(Duration(milliseconds: target));
        }
      case 'setVolume':
        if (value is num) {
          final v = value.toDouble().clamp(0.0, 100.0);
          _lastVolume = v > 0 ? v : _lastVolume;
          _muted = v == 0;
          await _player.setVolume(_effectiveVolume());
        }
      case 'setAudioBoost':
        if (value is num) {
          _audioBoost = value.round().clamp(100, 200);
          await _player.setVolume(_effectiveVolume());
        }
      case 'setHwDec':
        if (value is bool) {
          await _configureNativeProperties(hwDec: value);
        }
      case 'setMuted':
        _muted = value == true;
        await _player.setVolume(_effectiveVolume());
      case 'setSpeed':
        if (value is num) {
          await _player.setRate(value.toDouble().clamp(0.25, 4.0));
        }
      case 'setFit':
        final next = switch (value) {
          'cover' => BoxFit.cover,
          'fill' => BoxFit.fill,
          _ => BoxFit.contain,
        };
        if (mounted && next != _fit) setState(() => _fit = next);
      case 'setBrightness':
        if (value is num && mounted) {
          setState(() => _brightness = value.toDouble().clamp(0.25, 1.0));
        }
      case 'selectAudio':
        if (value is String) {
          final match = _player.state.tracks.audio
              .where((t) => t.id == value)
              .firstOrNull;
          if (match != null) await _player.setAudioTrack(match);
        }
      case 'selectQuality':
        if (value is String) {
          final match = _player.state.tracks.video
              .where((t) => t.id == value)
              .firstOrNull;
          if (match != null) await _player.setVideoTrack(match);
        }
      case 'retry':
      case 'retryRedirect':
        await _openMedia(
          _currentAddress,
          format: _currentFormat,
          resumeMs: _player.state.position.inMilliseconds,
          headers: _currentHeaders,
        );
      case 'quality':
        if (value is Map<String, dynamic>) {
          final seq = value['sequence'] as int? ?? 0;
          final ticket = value['ticket'] as String? ?? '';
          final format = value['format'] as String?;
          final seekable = value['seekable'] != false;
          final rawHeaders = value['headers'];
          final nextHeaders = <String, String>{
            if (rawHeaders is Map)
              for (final entry in rawHeaders.entries)
                if (entry.key is String && entry.value is String)
                  entry.key as String: entry.value as String,
          };
          if (ticket.isNotEmpty) {
            final resumePos = seekable
                ? _player.state.position.inMilliseconds
                : 0;
            _pendingSequence = seq;
            _currentAddress = ticket;
            _currentFormat = format;
            _currentHeaders = nextHeaders;
            await _openMedia(
              ticket,
              format: format,
              resumeMs: resumePos,
              headers: nextHeaders,
            );
          } else {
            widget.onStatus(-seq);
          }
        }
      case 'commitQuality':
        if (value is int) {
          _playingSequence = value;
          _activeAddress = _currentAddress;
          _activeFormat = _currentFormat;
          _activeHeaders = _currentHeaders;
        }
      case 'cancelQuality':
        _pendingSequence = 0;
        _currentAddress = _activeAddress;
        _currentFormat = _activeFormat;
        _currentHeaders = _activeHeaders;
      case 'flush':
        _emitProgress(force: true, requestId: value is int ? value : 0);
      case 'flushProgress':
        _emitProgress(force: true);
      case 'view':
        if (value is Map<String, dynamic>) {
          _trackProgress = value['progress'] == true;
          final sections = value['sections'];
          if (sections is Map<String, dynamic>) {
            final rows = sections['spans'] ?? sections['rows'];
            if (rows is List) {
              _sections = [
                for (final row in rows)
                  if (row is List &&
                      row.length == 3 &&
                      row[0] is String &&
                      row[1] is int &&
                      row[2] is int)
                    (
                      kind: row[0] as String,
                      startMs: row[1] as int,
                      endMs: row[2] as int,
                    ),
              ];
            }
          }
        }
      case 'embedded':
        if (value is Map<String, dynamic>) {
          final id = value['id'] as int? ?? 0;
          final slot = value['slot'] as int? ?? -1;
          if (slot == -2) {
            final pos = _player.state.position.inMilliseconds;
            final dur = _player.state.duration.inMilliseconds;
            widget.onText('$id:[$pos,$dur]');
            widget.onText('$id:end');
          } else if (slot == -1 || slot == -3) {
            final names = [
              for (final t in _player.state.tracks.subtitle)
                if (t.id != 'auto' && t.id != 'no')
                  [
                    if ((t.title ?? '').trim().isNotEmpty) t.title!.trim(),
                    if ((t.language ?? '').trim().isNotEmpty)
                      t.language!.trim(),
                  ].join(' · ').ifEmpty('Track ${t.id}'),
            ];
            widget.onText('$id:${encodeNativeJson(names)}');
            widget.onText('$id:end');
          } else if (slot >= 0) {
            final tracks = [
              for (final t in _player.state.tracks.subtitle)
                if (t.id != 'auto' && t.id != 'no') t,
            ];
            if (slot < tracks.length) {
              await _player.setSubtitleTrack(tracks[slot]);
            }
            widget.onText('$id:end');
          }
        }
      case 'reset':
        _cues.clear();
        _translated.clear();
        _activeCueIndex = -1;
        await _player.setSubtitleTrack(SubtitleTrack.no());
        if (mounted && _activeCaption.isNotEmpty) {
          setState(() => _activeCaption = '');
        }
      case 'append':
        if (value is Map<String, dynamic>) {
          if (value['first'] == true) {
            _cues.clear();
            _translated.clear();
            await _player.setSubtitleTrack(SubtitleTrack.no());
          }
          final rows = value['rows'];
          if (rows is List) {
            for (final r in rows) {
              if (r is List && r.length >= 3 && r[0] is int && r[1] is int) {
                _cues.add((
                  startMs: r[0] as int,
                  endMs: r[1] as int,
                  text: '${r[2]}',
                ));
              }
            }
          }
          _activeCueIndex = -1;
          _updateCaptionFor(_player.state.position.inMilliseconds);
        }
      case 'translated':
        if (value is List && value.length >= 3 && value[1] is int) {
          final start = value[1] as int;
          final lines = value[2];
          if (lines is List) {
            for (var i = 0; i < lines.length; i++) {
              _translated[start + i] = '${lines[i]}';
            }
            _activeCueIndex = -1;
            _updateCaptionFor(_player.state.position.inMilliseconds);
          }
        }
      case 'beginTranslation':
        if (value is Map<String, dynamic> && value['id'] is int) {
          _stagedSwapId = value['id'] as int;
          _stagedTranslated.clear();
        }
      case 'stageTranslation':
        if (value is List &&
            value.length >= 3 &&
            value[0] == _stagedSwapId &&
            value[1] is int &&
            value[2] is List) {
          final start = value[1] as int;
          final lines = value[2] as List;
          for (var i = 0; i < lines.length; i++) {
            _stagedTranslated[start + i] = '${lines[i]}';
          }
        }
      case 'commitTranslation':
        if (value is Map<String, dynamic> && value['id'] is int) {
          final id = value['id'] as int;
          if (_stagedSwapId == id) {
            _translated
              ..clear()
              ..addAll(_stagedTranslated);
            _stagedTranslated.clear();
            _bilingual = value['bilingual'] == true;
            _activeCueIndex = -1;
            _updateCaptionFor(_player.state.position.inMilliseconds);
            widget.onText('swap:$id:ok');
          } else {
            widget.onText('swap:$id:failed');
          }
        }
      case 'confirmTranslation':
      case 'abortTranslation':
        _stagedSwapId = null;
        _stagedTranslated.clear();
      case 'clearTranslations':
        _translated.clear();
        _activeCueIndex = -1;
        _updateCaptionFor(_player.state.position.inMilliseconds);
      case 'display':
        if (value is Map<String, dynamic>) {
          _bilingual = value['bilingual'] == true;
          final delay = value['delay'];
          if (delay is num) _captionDelayMs = delay.round();
          _activeCueIndex = -1;
          _updateCaptionFor(_player.state.position.inMilliseconds);
        }
      case 'captionStyle':
        if (value is List && value.length >= 2 && mounted) {
          setState(() {
            _captionSize = (value[0] as num?)?.round() ?? 1;
            _captionContrast = (value[1] as num?)?.round() ?? 1;
          });
        }
      case 'captionInset':
        if (value is num && mounted) {
          setState(() => _captionInset = value.toDouble().clamp(0.0, 0.5));
        }
    }
  }

  @override
  void dispose() {
    _errorTimer?.cancel();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = switch (_captionSize) {
      0 => 14.0,
      2 => 22.0,
      _ => 18.0,
    };
    final bgAlpha = switch (_captionContrast) {
      0 => 0.35,
      2 => 0.88,
      _ => 0.65,
    };
    return IgnorePointer(
      ignoring: widget.passThroughPointers,
      child: Semantics(
        label: widget.label,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: Colors.black,
              child: Video(controller: _controller, fit: _fit, controls: null),
            ),
            if (_brightness < 0.99)
              ColoredBox(
                color: Colors.black.withValues(
                  alpha: (1.0 - _brightness).clamp(0.0, 0.75),
                ),
              ),
            if (_activeCaption.isNotEmpty)
              Positioned(
                left: 24,
                right: 24,
                bottom: 24 + MediaQuery.sizeOf(context).height * _captionInset,
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: bgAlpha),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      child: Text(
                        _activeCaption,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: fontSize,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
