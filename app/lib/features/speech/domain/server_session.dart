import 'dart:math';
import 'dart:typed_data';

import 'speech.dart';
import 'speech_server.dart';

/// Correlate a single platform session or bridge request without book data.
String newSpeechToken() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// An explicit Play grants the selected engine access to one book. The
/// platform owns the cursor but cannot supply arbitrary strings or URLs.
/// Finished sessions and removed queue entries release the corresponding text.
final class ServerSession {
  ServerSession(this._synthesis);
  final SpeechSynthesis _synthesis;
  String? _token, _request;
  Narration? _playing, _next;
  ({Narration target, Object ticket})? _switching;
  SpeechServer? _server;
  SpeechServer? get active => _server;

  SpeechServer? forBook(int id) => _playing?.bookId == id ? active : null;

  String? start(Narration chapter) {
    clear();
    if (chapter.server == null) return null;
    _server = chapter.server;
    _playing = chapter;
    return _token = newSpeechToken();
  }

  bool _allowed(String after, Narration? chapter) {
    final current = _select(after);
    return current != null &&
        (chapter == null ||
            (chapter.bookId == current.bookId &&
                chapter.remember == current.remember));
  }

  bool stage(String after, Narration? chapter) {
    if (!_allowed(after, chapter)) return false;
    _next = chapter;
    return true;
  }

  /// A manual jump races the queued chapter. Keep both eligible until native
  /// playback confirms one. A stale acknowledgment cannot undo that choice.
  void Function(bool) replace(String after, Narration target) {
    if (!_allowed(after, target)) return (_) {};
    final ticket = Object();
    _switching = (target: target, ticket: ticket);
    return (accepted) {
      if (_switching?.ticket != ticket) return;
      if (accepted) _select(target.id);
      _switching = null;
    };
  }

  Narration? _select(String id) {
    if (_playing?.id == id) return _playing;
    final target = _switching?.target;
    if (target?.id != id && _next?.id != id) return null;
    _playing = target?.id == id ? target : _next;
    _switching = null;
    _next = null;
    return _playing;
  }

  Future<Uint8List?> request(
    Object? args, {
    void Function(SynthesisFailure)? onFailure,
  }) async {
    final server = active;
    if (server == null) return null;
    if (args
        case {
          'renderer': final String token,
          'request': final String request,
          'id': final String id,
          'start': final int start,
          'length': final int length,
        }
        when token == _token &&
            request.isNotEmpty &&
            length > 0 &&
            length <= 320 &&
            start >= 0) {
      final chapter = _select(id);
      if (chapter == null ||
          (server.offline && !chapter.remember) ||
          start > chapter.text.length - length) {
        return null;
      }
      _request = request;
      try {
        final result = await _synthesis.render(
          server,
          chapter.text.substring(start, start + length),
        );
        if (_token == token && _request == request) return result;
      } on SynthesisFailure catch (failure) {
        if (_token == token && _request == request) onFailure?.call(failure);
      } on Exception {
        // Only a generic failure crosses the platform channel.
      } finally {
        if (_token == token && _request == request) _request = null;
      }
    }
    return null;
  }

  void cancel(Object? args) {
    if (args
        case {'renderer': final String token, 'request': final String request}
        when token == _token && _request == request) {
      _request = null;
      _synthesis.cancel();
    }
  }

  void release(Object? args) {
    if (args case {'renderer': final String token} when token == _token) {
      clear();
    }
  }

  void clear() {
    if (_request != null) _synthesis.cancel();
    _request = null;
    _token = null;
    _server = null;
    _playing = null;
    _switching = null;
    _next = null;
  }
}
