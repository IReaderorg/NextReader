import 'dart:typed_data';

import 'speech_server.dart';

/// Persisted neural TTS engine configuration managed in Audio Studio.
final class AudioEngineProfile {
  const AudioEngineProfile({
    required this.id,
    required this.name,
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

  final String id;
  final String name;
  final ServerKind kind;
  final String address;
  final String speaker;
  final String language;
  final String model;
  final double speed;
  final String apiName;
  final String parameters;
  final int outputIndex;
  final bool legacy;

  SpeechServer toServer() => switch (kind) {
    ServerKind.coqui => SpeechServer.coqui(
      address,
      speaker: speaker,
      language: language,
    ),
    ServerKind.piper => SpeechServer.piper(address, voice: speaker),
    ServerKind.openai => SpeechServer.openai(
      address,
      model: model,
      voice: speaker,
      speed: speed,
    ),
    ServerKind.gradio => SpeechServer.gradio(
      address,
      name: apiName,
      parameters: parameters,
      output: outputIndex,
      legacy: legacy,
    ),
  };

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'address': address,
    'speaker': speaker,
    'language': language,
    'model': model,
    'speed': speed,
    'apiName': apiName,
    'parameters': parameters,
    'outputIndex': outputIndex,
    'legacy': legacy,
  };

  static AudioEngineProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final kindRaw = raw['kind'];
    final address = raw['address'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        kindRaw is! String ||
        address is! String ||
        address.trim().isEmpty) {
      return null;
    }
    final kind = ServerKind.values.where((k) => k.name == kindRaw).firstOrNull;
    if (kind == null) return null;
    final speedRaw = raw['speed'];
    final outputRaw = raw['outputIndex'];
    return AudioEngineProfile(
      id: id,
      name: name.trim(),
      kind: kind,
      address: address.trim(),
      speaker: raw['speaker'] is String ? raw['speaker'] as String : '',
      language: raw['language'] is String ? raw['language'] as String : '',
      model: raw['model'] is String ? raw['model'] as String : '',
      speed: speedRaw is num ? speedRaw.toDouble().clamp(0.25, 4.0) : 1.0,
      apiName: raw['apiName'] is String ? raw['apiName'] as String : '',
      parameters: raw['parameters'] is String
          ? raw['parameters'] as String
          : '["{text}"]',
      outputIndex: outputRaw is int ? outputRaw.clamp(0, 31) : 0,
      legacy: raw['legacy'] == true,
    );
  }
}

/// Basic metadata extracted from a validated 16-bit PCM WAV buffer.
final class WaveMetadata {
  const WaveMetadata({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.bytes,
    required this.durationSeconds,
  });

  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int bytes;
  final double durationSeconds;

  static WaveMetadata? parse(Uint8List wav) {
    if (wav.length < 44) return null;
    final data = ByteData.sublistView(wav);
    final channels = data.getUint16(22, Endian.little);
    final sampleRate = data.getUint32(24, Endian.little);
    final byteRate = data.getUint32(28, Endian.little);
    final bitsPerSample = data.getUint16(34, Endian.little);
    if (channels <= 0 || sampleRate <= 0 || byteRate <= 0) return null;
    final payloadBytes = (wav.length - 44).clamp(0, wav.length);
    return WaveMetadata(
      sampleRate: sampleRate,
      channels: channels,
      bitsPerSample: bitsPerSample,
      bytes: wav.length,
      durationSeconds: payloadBytes / byteRate,
    );
  }
}

abstract interface class AudioStudioStore {
  Future<List<AudioEngineProfile>> loadProfiles();
  Future<void> saveProfile(AudioEngineProfile profile);
  Future<void> deleteProfile(String id);
  Future<String?> activeProfileId();
  Future<void> setActiveProfileId(String? id);
}
