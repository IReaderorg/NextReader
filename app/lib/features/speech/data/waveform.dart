import 'dart:typed_data';

import '../domain/speech_server.dart';

/// Play only bounded, uncompressed 16-bit PCM. Never give a native player a
/// server-controlled URL, playlist or external media reference.
Uint8List checkedWave(Uint8List bytes) {
  const invalid = SynthesisFailure();
  final data = ByteData.sublistView(bytes);
  int long(int index) => data.getUint32(index, Endian.little);
  int word(int index) => data.getUint16(index, Endian.little);
  String tag(int index) => String.fromCharCodes(bytes, index, index + 4);
  if (bytes.length < 44 ||
      tag(0) != 'RIFF' ||
      long(4) != bytes.length - 8 ||
      tag(8) != 'WAVE') {
    throw invalid;
  }
  int? byteRate;
  var block = 0;
  // A bounded payload can still hide hundreds of thousands of tiny metadata
  // chunks. Stop inspecting the header before that becomes a UI-thread stall.
  var chunks = 0;
  for (int offset = 12; offset + 8 <= bytes.length;) {
    if (++chunks > 64 || offset > 64 * 1024) throw invalid;
    final id = tag(offset);
    final size = long(offset + 4);
    offset += 8;
    if (size > bytes.length - offset) throw invalid;
    if (id == 'fmt ') {
      if (byteRate != null ||
          size < 16 ||
          word(offset) != 1 ||
          word(offset + 14) != 16) {
        throw invalid;
      }
      final channels = word(offset + 2);
      final rate = long(offset + 4);
      block = channels * 2;
      byteRate = rate * block;
      if (channels < 1 ||
          channels > 2 ||
          rate < 8000 ||
          rate > 96000 ||
          long(offset + 8) != byteRate ||
          word(offset + 12) != block) {
        throw invalid;
      }
    } else if (id == 'data') {
      if (byteRate == null ||
          size == 0 ||
          size % block != 0 ||
          size > byteRate * 90 ||
          offset + size != bytes.length) {
        throw invalid;
      }
      return bytes;
    }
    offset += size + (size & 1);
  }
  throw invalid;
}
