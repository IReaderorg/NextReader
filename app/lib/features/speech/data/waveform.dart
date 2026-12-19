import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart' show ensureEngine;
import '../domain/speech_server.dart' show SynthesisFailure;

// The engine accepts a data chunk starting at most 64 KiB from the start
// of the file. Send just that prefix and its 8-byte chunk header.
const _maxPrefix = 64 * 1024 + 8;

Future<void> validateWave(Uint8List bytes) async {
  try {
    await ensureEngine();
    await api.validateWave(
      header: bytes.length > _maxPrefix
          ? Uint8List.sublistView(bytes, 0, _maxPrefix)
          : bytes,
      size: bytes.length,
    );
  } on Object catch (error) {
    throw SynthesisFailure('validate', error);
  }
}
