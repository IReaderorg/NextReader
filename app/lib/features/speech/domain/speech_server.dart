import 'dart:convert';
import 'dart:typed_data';

import '../../../shared/domain/trusted_endpoint.dart';

enum ServerKind { coqui, gradio }

/// A user-supplied, anonymous endpoint. Parsing and selecting never make a
/// request. Caller separately authorizes a session when tapping Play.
final class SpeechServer {
  const SpeechServer._(
    this.kind,
    this.service, {
    this.speaker = '',
    this.language = '',
    this.parameters = const [],
    this.output = 0,
    this.legacy = false,
  });
  final ServerKind kind;
  final Uri service;
  final String speaker, language;
  final List<Object?> parameters;
  final int output;
  final bool legacy;

  factory SpeechServer.coqui(
    String address, {
    String speaker = '',
    String language = '',
  }) {
    final service = trustedEndpoint(address, '/api/tts').endpoint;
    for (final id in [speaker.trim(), language.trim()]) {
      if (!RegExp(r'^[a-zA-Z0-9_. -]{0,96}$').hasMatch(id) ||
          id.contains('..')) {
        throw const FormatException('Use a speaker ID or language code.');
      }
    }
    return SpeechServer._(
      ServerKind.coqui,
      service,
      speaker: speaker.trim(),
      language: language.trim(),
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
  const SynthesisFailure();
}

abstract interface class SpeechSynthesis {
  Future<Uint8List> render(SpeechServer server, String passage);
  void cancel();
}
