import 'dart:typed_data';

enum ServerKind { coqui, gradio, piper, openai }

/// A draft or a canonical server returned by the engine. Choosing a server
/// does not authorize any text to leave the device.
final class SpeechServer {
  const SpeechServer({
    required this.kind,
    required this.address,
    this.speaker = '',
    this.language = '',
    this.model = '',
    this.speed = 1.0,
    this.apiName = '',
    this.parameters = '["{text}"]',
    this.outputIndex = 0,
    this.legacy = false,
  });

  final ServerKind kind;
  final String address, speaker, language, model, apiName, parameters;
  final double speed;
  final int outputIndex;
  final bool legacy;
}

enum SpeechIssue {
  endpoint,
  identifier,
  model,
  speed,
  method,
  parameters,
  rejected,
  cancelled,
  busy,
  timeout,
  unavailable,
  tooLarge,
  badResponse,
  storage,
  stale,
  name,
}

final class SynthesisFailure implements Exception {
  const SynthesisFailure([
    this.operation = 'synthesis',
    this.cause,
    this.issue = SpeechIssue.unavailable,
  ]);

  final String operation;
  final Object? cause;
  final SpeechIssue issue;
}

abstract interface class SpeechSynthesis {
  Future<Uint8List> render(SpeechServer server, String passage);
  void cancel();
}

final class WaveMetadata {
  const WaveMetadata({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.bytes,
    required this.durationSeconds,
  });
  final int sampleRate, channels, bitsPerSample, bytes;
  final double durationSeconds;
}

/// Probes use a separate request from playback so closing Audio Studio cannot
/// interrupt an approved listening session.
abstract interface class SpeechProbe {
  Future<SpeechServer> validate(SpeechServer server);
  Future<WaveMetadata> probe(SpeechServer server, String sample);
  void cancel();
}
