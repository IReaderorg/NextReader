import 'dart:typed_data';

import '../domain/passage.dart';
import '../domain/server_session.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';

/// The browser adapter receives verified WAV audio only. It never has access
/// to the provider address or chapter text.
abstract interface class WebAudioOutput {
  Future<void> prepare();
  Future<void> play(
    Uint8List audio, {
    required double rate,
    required void Function() onStart,
  });
  void stop();
  Future<void> dispose();
}

/// Translate the browser player's paragraph cursor into the same bounded
/// platform requests as Android and Windows. Rust chooses safe split points.
final class WebServerPlayback {
  WebServerPlayback(this._session, this._audio, this._passageEnds);

  final ServerSession _session;
  final WebAudioOutput _audio;
  final Future<List<int>> Function(String text) _passageEnds;

  String? _token, _request;
  int _generation = 0;
  Narration? _chapter;
  SpokenRange? _range;
  List<int> _ends = const [];
  int _segment = 0;

  void start(Narration chapter) {
    release();
    _token = _session.start(chapter);
  }

  bool stage(String after, Narration? chapter) =>
      _session.stage(after, chapter);

  bool switchChapter(String after, Narration chapter) {
    if (!stage(after, chapter)) return false;
    _session.replace(after, chapter)(true);
    return true;
  }

  Future<void> speak(
    Narration chapter,
    SpokenRange range, {
    required double rate,
    required void Function() onStart,
    bool Function()? canContinue,
  }) async {
    stop();
    final generation = _generation;
    bool current() => generation == _generation && canContinue?.call() != false;
    final token = _token;
    if (token == null) throw const SynthesisFailure('session');
    // Unlock the device during Play, before sending a passage to the engine.
    await _audio.prepare();
    if (!current()) return;
    if (!identical(_chapter, chapter) ||
        _range != range ||
        _segment >= _ends.length) {
      final length = range.end - range.start;
      final ends = length <= 320
          ? [length]
          : await _passageEnds(chapter.text.substring(range.start, range.end));
      if (!current()) return;
      if (ends.isEmpty || ends.last != length) {
        throw const SynthesisFailure('passages');
      }
      _ends = ends;
      _segment = 0;
      _chapter = chapter;
      _range = range;
    }
    while (_segment < _ends.length) {
      // A long passage can span multiple requests without returning to
      // the controller. Check before sending more text.
      if (!current()) return;
      final start = range.start + (_segment == 0 ? 0 : _ends[_segment - 1]);
      final end = range.start + _ends[_segment];
      if (end <= start || end > range.end || end - start > 320) {
        throw const SynthesisFailure('passages');
      }
      if (chapter.text.substring(start, end).trim().isEmpty) {
        _segment++;
        continue;
      }
      final request = _request = '$generation-$_segment';
      SynthesisFailure? failure;
      final bytes = await _session.request({
        'renderer': token,
        'request': request,
        'id': chapter.id,
        'start': start,
        'length': end - start,
      }, onFailure: (error) => failure = error);
      if (generation != _generation) return;
      _request = null;
      if (!current()) return;
      if (bytes == null) throw failure ?? const SynthesisFailure('render');
      await _audio.play(
        bytes,
        rate: rate,
        onStart: () {
          if (generation == _generation) onStart();
        },
      );
      if (generation != _generation) return;
      _segment++;
    }
  }

  void stop() {
    _generation++;
    if (_request != null) {
      _session.cancel({'renderer': _token, 'request': _request});
      _request = null;
    }
    _audio.stop();
  }

  void release() {
    stop();
    _session.release({'renderer': _token});
    _token = null;
    _chapter = null;
    _range = null;
    _ends = const [];
    _segment = 0;
  }

  Future<void> dispose() {
    release();
    return _audio.dispose();
  }
}
