import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../../platform/secure_vault.dart';
import '../domain/speech_server.dart';

/// Endpoint-specific device keys never enter profile fields or app settings.
final class DeviceSpeechKeys implements SpeechKeys {
  late final _vault = PlatformVault('omnira.speech.keys.v1');

  @override
  bool supports(SpeechServer server) =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.windows) &&
      server.kind == ServerKind.openai &&
      server.address.startsWith('https://');

  String _slot(SpeechServer server) =>
      'omnira.speech.v1.${sha256.convert(utf8.encode(server.address))}';

  Future<String?> read(SpeechServer server) async {
    if (!supports(server)) return null;
    try {
      return await _vault.read(_slot(server));
    } catch (_) {
      throw const SynthesisFailure('voiceKey', null, SpeechIssue.storage);
    }
  }

  @override
  Future<bool> has(SpeechServer server) async => await read(server) != null;

  @override
  Future<void> replace(SpeechServer server, String? secret) async {
    if (!supports(server) ||
        (secret != null &&
            (secret.isEmpty ||
                secret.length > 4096 ||
                secret.codeUnits.any((unit) => unit < 33 || unit > 126)))) {
      throw const SynthesisFailure('voiceKey', null, SpeechIssue.rejected);
    }
    try {
      await _vault.replace(_slot(server), secret);
    } catch (_) {
      throw const SynthesisFailure('voiceKey', null, SpeechIssue.storage);
    }
  }
}

final deviceSpeechKeys = DeviceSpeechKeys();
