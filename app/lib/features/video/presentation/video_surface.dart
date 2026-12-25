import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/subtitles.dart';
import 'video_document.dart';
import 'video_surface_io.dart'
    if (dart.library.js_interop) 'video_surface_web.dart';

/// Commands only on explicit actions and subtitle batches. Play/pause, seek,
/// timing, captions and video decoding all stay inside the platform view.
class VideoControls {
  Future<void> Function(String)? _send;
  bool get ready => _send != null;

  Future<void> _command(String action, [Object? value]) async {
    final send = _send;
    if (send == null) return;
    await send(jsonEncode({'action': action, 'value': value}));
  }

  int _readId = 0;
  int _remaining = 0;
  List<String> _chunks = [];
  Completer<List<String>>? _awaiting;

  void _readChunk(String message) {
    final active = _awaiting;
    if (active == null || active.isCompleted) return;
    final prefix = '$_readId:';
    if (!message.startsWith(prefix)) return;
    final body = message.substring(prefix.length);
    _remaining -= body.length;
    if (body == 'end') {
      active.complete(_chunks);
    } else if (_remaining < 0 || _chunks.length >= 128 ||
        body.length > 131072 || !body.startsWith('[')) {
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
      await _command('embedded', {'id': ++_readId, 'slot': slot});
      return await pending.future.timeout(
        Duration(seconds: slot < 0 ? 1 : 8),
        onTimeout: () => const [],
      );
    } finally {
      if (identical(_awaiting, pending)) cancelText();
    }
  }

  /// One decoder sample on a preview or handoff action, never on a timer.
  Future<({int positionMs, int durationMs})> playbackWindow() async {
    final chunks = await embedded(-2);
    if (chunks.length == 1 && chunks.single.length <= 24) {
      try {
        if (jsonDecode(chunks.single) case [int position, int duration]
            when position >= 0 && position <= 0xffffffff &&
                duration >= 0 && duration <= 0xffffffff) {
          return (positionMs: position, durationMs: duration);
        }
      } on FormatException {
        // The decoder has no usable timing sample.
      }
    }
    return (positionMs: 0, durationMs: 0);
  }

  Future<int> positionMs() async => (await playbackWindow()).positionMs;

  Future<List<String>> trackNames() async {
    try {
      final result = await embedded(-1);
      if (result.length != 1 || result.single.length > 32768) return const [];
      final tracks = jsonDecode(result.single) as List;
      return tracks.whereType<String>().take(32).toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  int _sequence = 0;
  Completer<bool>? _pending;

  void _acknowledge(int code) {
    final pending = _pending;
    if (code.abs() == _sequence && pending != null && !pending.isCompleted) {
      pending.complete(code > 0);
    }
  }

  /// Keep the previous lease alive until the new decoder can play a frame.
  Future<bool> changeQuality(String address, String? format, bool seekable) async {
    if (!ready || _pending != null) return false;
    final result = Completer<bool>();
    _pending = result;
    try {
      await _command('quality', {
        'sequence': ++_sequence,
        'ticket': address,
        'format': format,
        'seekable': seekable,
      });
      return await result.future.timeout(
        const Duration(seconds: 23),
        onTimeout: () => false,
      );
    } finally {
      _pending = null;
    }
  }

  Future<void> play() => _command('play');
  Future<void> pause() => _command('pause');
  Future<void> seekTo(int milliseconds) => _command('seek', milliseconds);

  Future<void> resetCaptions() => _command('reset');

  Future<void> append(List<SubtitleCue> cues) => _command('append', [
    for (final cue in cues) [cue.startMs, cue.endMs, cue.text],
  ]);

  Future<void> translated(int start, List<String> texts) =>
      _command('translated', [start, texts]);

  Future<void> display({
    required bool visible,
    required bool translated,
    required bool bilingual,
    required int delay,
  }) => _command('display', {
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
    required this.controls,
    required this.onItem,
    required this.onSeek,
    required this.onFailedStream,
    required this.onUnavailable,
  });

  final String? address;
  final String? format;
  final bool seekable;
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Preserve the decoder, selected local files, seek position and tracks
    // when the app bar, keyboard, viewport or screen orientation changes.
    _document ??= playerDocument(
      context, widget.address, format: widget.format, seekable: widget.seekable,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      unawaited(widget.controls.pause().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    widget.controls._acknowledge(-widget.controls._sequence);
    widget.controls.cancelText();
    widget.controls._send = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformVideoSurface(
    document: _document!,
    label: context.l10n.videoPlayer,
    onReady: (send) {
      if (!mounted) return;
      widget.controls._send = send;
      if (widget.address != null) widget.onItem();
    },
    onItem: widget.onItem,
    onSeek: widget.onSeek,
    onText: widget.controls._readChunk,
    onStatus: (code) {
      if (code == 0) {
        widget.onFailedStream();
      } else {
        widget.controls._acknowledge(code);
      }
    },
    onUnavailable: widget.onUnavailable,
  );
}
