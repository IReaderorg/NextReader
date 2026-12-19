import 'dart:convert';
import 'dart:typed_data';

import '../../../shared/domain/trusted_endpoint.dart';

enum ServerKind { coqui, gradio, piper, openai }

/// A user-supplied, anonymous endpoint. Parsing and selecting never make a
/// request. Caller separately authorizes a session when tapping Play.
final class SpeechServer {
  const SpeechServer._(
    this.kind,
    this.service, {
    this.speaker = '',
    this.language = '',
    this.model = '',
    this.speed = 1.0,
    this.parameters = const [],
    this.output = 0,
    this.legacy = false,
  });
  final ServerKind kind;
  final Uri service;
  final String speaker, language, model;
  final double speed;
  final List<Object?> parameters;
  final int output;
  final bool legacy;

  static void _validateIdentifier(String value, String message) {
    if (!RegExp(r'^[a-zA-Z0-9_.: -]{0,96}$').hasMatch(value) ||
        value.contains('..')) {
      throw FormatException(message);
    }
  }

  factory SpeechServer.coqui(
    String address, {
    String speaker = '',
    String language = '',
  }) {
    final service = trustedEndpoint(address, '/api/tts').endpoint;
    _validateIdentifier(speaker.trim(), 'Use a speaker ID or language code.');
    _validateIdentifier(language.trim(), 'Use a speaker ID or language code.');
    return SpeechServer._(
      ServerKind.coqui,
      service,
      speaker: speaker.trim(),
      language: language.trim(),
    );
  }

  /// Piper HTTP TTS server (`POST /` JSON `{"text": ..., "voice": ...}`).
  factory SpeechServer.piper(String address, {String voice = ''}) {
    final service = trustedEndpoint(address, '/').endpoint;
    _validateIdentifier(voice.trim(), 'Use a valid Piper voice name.');
    return SpeechServer._(ServerKind.piper, service, speaker: voice.trim());
  }

  /// OpenAI-compatible / Kokoro-FastAPI TTS (`POST /v1/audio/speech` returning WAV).
  factory SpeechServer.openai(
    String address, {
    String model = 'kokoro',
    String voice = 'af_heart',
    double speed = 1.0,
  }) {
    final service = trustedEndpoint(address, '/v1/audio/speech').endpoint;
    final cleanModel = model.trim().isEmpty ? 'kokoro' : model.trim();
    final cleanVoice = voice.trim().isEmpty ? 'af_heart' : voice.trim();
    _validateIdentifier(cleanModel, 'Use a valid TTS model name.');
    _validateIdentifier(cleanVoice, 'Use a valid TTS voice name.');
    if (!speed.isFinite || speed < 0.25 || speed > 4.0) {
      throw const FormatException('Speed must be between 0.25 and 4.0.');
    }
    return SpeechServer._(
      ServerKind.openai,
      service,
      model: cleanModel,
      speaker: cleanVoice,
      speed: speed,
    );
  }

  factory SpeechServer.gradio(
    String address, {
    required String name,
    String parameters = '["{text}"]',
    int output = 0,
    bool legacy = false,
  }) {
    final method = name.trim().replaceFirst(RegExp(r'^/'), '');
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(method) ||
        output < 0 ||
        output > 31) {
      throw const FormatException(
        'Use an API name and an audio output index from 0 to 31.',
      );
    }
    final path = legacy ? '/call/$method' : '/gradio_api/call/$method';
    final service = trustedEndpoint(address, path).endpoint;
    const invalid = FormatException(
      'Use a JSON array with "{text}" once and optional simple values.',
    );
    if (parameters.length > 2048) throw invalid;
    Object? data;
    try {
      data = jsonDecode(parameters);
    } on FormatException {
      throw invalid;
    }
    if (data is! List ||
        data.length > 32 ||
        data.where((x) => x == '{text}').length != 1 ||
        data.any((x) => x is List || x is Map || x is num && !x.isFinite)) {
      throw invalid;
    }
    return SpeechServer._(
      ServerKind.gradio,
      service,
      parameters: List<Object?>.unmodifiable(data),
      output: output,
      legacy: legacy,
    );
  }
}

final class SynthesisFailure implements Exception {
  const SynthesisFailure([this.operation = 'synthesis', this.cause]);

  final String operation;
  final Object? cause;
}

abstract interface class SpeechSynthesis {
  Future<Uint8List> render(SpeechServer server, String passage);
  void cancel();
}
