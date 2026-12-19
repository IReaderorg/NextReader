import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'web_server_playback.dart';

@JS('AudioContext')
extension type _AudioContext._(JSObject _) implements JSObject {
  external _AudioContext();
  external String get state;
  external JSPromise<JSAny?> resume();
  external JSPromise<JSAny?> close();
  external JSObject get destination;
  external JSPromise<JSObject> decodeAudioData(JSArrayBuffer data);
  external _Source createBufferSource();
}

extension type _Source._(JSObject _) implements JSObject {
  external set buffer(JSObject value);
  external _Rate get playbackRate;
  external set onended(JSFunction? handler);
  external void connect(JSObject destination);
  external void disconnect();
  external void start();
  external void stop();
}

extension type _Rate._(JSObject _) implements JSObject {
  external set value(double value);
}

/// Keep one audio context per player and a single, interruptible source.
/// The browser takes ownership of a detached copy during decoding.
final class BrowserAudioOutput implements WebAudioOutput {
  _AudioContext? _context;
  _Source? _source;
  Completer<void>? _ended;
  int _generation = 0;

  @override
  Future<void> prepare() async {
    final context = _context ??= _AudioContext();
    if (context.state != 'running') {
      await context.resume().toDart.timeout(const Duration(seconds: 5));
    }
    if (context.state != 'running') throw StateError('audio');
  }

  @override
  Future<void> play(
    Uint8List audio, {
    required double rate,
    required void Function() onStart,
  }) async {
    stop();
    final generation = _generation;
    final context = _context!;
    final data = Uint8List.fromList(audio).buffer.toJS;
    final decoded = await context.decodeAudioData(data).toDart;
    if (generation != _generation) return;
    final source = context.createBufferSource();
    final ended = Completer<void>();
    _source = source;
    _ended = ended;
    try {
      source.buffer = decoded;
      source.playbackRate.value = rate;
      source.connect(context.destination);
      source.onended = ((JSAny? event) {
        if (!ended.isCompleted) ended.complete();
      }).toJS;
      source.start();
      onStart();
      await ended.future;
    } finally {
      if (generation == _generation) {
        _source = null;
        _ended = null;
        source.onended = null;
        source.disconnect();
      }
    }
  }

  @override
  void stop() {
    _generation++;
    final source = _source;
    final ended = _ended;
    _source = null;
    _ended = null;
    if (source != null) {
      source.onended = null;
      source.stop();
      source.disconnect();
    }
    if (ended != null && !ended.isCompleted) ended.complete();
  }

  @override
  Future<void> dispose() async {
    stop();
    final context = _context;
    _context = null;
    if (context != null) await context.close().toDart;
  }
}
