import 'dart:async';
import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../domain/server_session.dart';
import '../domain/speech_server.dart';
import 'speech_bridge.dart';

/// Split an oversized paragraph once. Offsets from the engine are exclusive
/// UTF-16 ends, shared by every subsequent play of that paragraph.
Future<List<int>> speechPassageEnds(String text) =>
    speechCall('passages', () async {
      await ensureEngine();
      return api.speechPassageEnds(text: text);
    });

/// One instance per listener or sample tester. Request IDs only correlate
/// cancellation. Provider requests, limits and audio checks belong to Rust.
final class ServerSynthesis implements SpeechSynthesis, SpeechProbe {
  String? _pending;

  @override
  Future<SpeechServer> validate(SpeechServer server) =>
      speechCall('validate', () async {
        await ensureEngine();
        return decodeSpeechServer(
          await api.speechValidate(server: encodeSpeechServer(server)),
        );
      });

  @override
  Future<Uint8List> render(SpeechServer server, String passage) => _send(
    'render',
    (id) => api.speechRender(
      server: encodeSpeechServer(server),
      passage: passage,
      approved: true,
      requestId: id,
    ),
  );

  @override
  Future<WaveMetadata> probe(SpeechServer server, String sample) =>
      _send('probe', (id) async {
        final result = await api.speechProbe(
          server: encodeSpeechServer(server),
          passage: sample,
          approved: true,
          requestId: id,
        );
        return WaveMetadata(
          sampleRate: result.sampleRate,
          channels: result.channels,
          bitsPerSample: result.bitsPerSample,
          bytes: result.bytes,
          durationSeconds: result.durationSeconds,
        );
      });

  Future<T> _send<T>(String operation, Future<T> Function(String) send) =>
      speechCall(operation, () async {
        cancel();
        final id = _pending = newSpeechToken();
        void check() {
          if (_pending != id) {
            throw SynthesisFailure(operation, null, SpeechIssue.cancelled);
          }
        }

        try {
          await ensureEngine();
          check();
          final result = await send(id);
          check();
          return result;
        } finally {
          if (_pending == id) _pending = null;
        }
      });

  @override
  void cancel() {
    final id = _pending;
    if (id == null) return;
    _pending = null;
    unawaited(_cancel(id));
  }

  Future<void> _cancel(String id) async {
    try {
      await ensureEngine();
      await api.speechCancel(requestId: id);
    } catch (_) {
      // A lost cancellation acknowledgment cannot reactivate local playback.
    }
  }
}
