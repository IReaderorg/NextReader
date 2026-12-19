import 'dart:convert';
import 'dart:typed_data';

Uint8List waveBytes({int size = 320}) {
  final wav = Uint8List(44 + size);
  final data = ByteData.sublistView(wav);
  void word(int at, int value) => data.setUint16(at, value, Endian.little);
  void long(int at, int value) => data.setUint32(at, value, Endian.little);
  void tag(int at, String s) => wav.setAll(at, ascii.encode(s));
  tag(0, 'RIFF');
  long(4, wav.length - 8);
  tag(8, 'WAVEfmt ');
  long(16, 16);
  word(20, 1);
  word(22, 1);
  long(24, 16000);
  long(28, 32000);
  word(32, 2);
  word(34, 16);
  tag(36, 'data');
  long(40, size);
  return wav;
}
