import 'dart:io';
import 'dart:typed_data';

import 'package:nextreader/features/reader/domain/reader_font.dart';
import 'package:nextreader/features/reader/data/fonts/sfnt.dart';

void _expect(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

void _reject(String reason, Uint8List bytes) {
  try {
    verifyTypeface(bytes);
  } on ReaderFontFailure {
    return;
  }
  throw StateError('Accepted $reason');
}

int _entry(ByteData file, String tag) {
  for (int offset = 12; offset < 12 + 16 * file.getUint16(4); offset += 16) {
    if (String.fromCharCodes(file.buffer.asUint8List(offset, 4)) == tag) {
      return offset;
    }
  }
  throw StateError('Missing test table');
}

// Recompute both sums to exercise structural checks below the directory.
void _mutate(
  Uint8List clean,
  String tag,
  void Function(ByteData table) change,
) {
  final data = ByteData.sublistView(Uint8List.fromList(clean));
  final head = data.getUint32(_entry(data, 'head') + 8);
  data.setUint32(head + 8, 0);
  final entry = _entry(data, tag);
  final start = data.getUint32(entry + 8);
  final length = data.getUint32(entry + 12);
  change(ByteData.view(data.buffer, start, length));
  int sum(int from, int size) {
    int total = 0;
    for (int i = from; i < from + size; i += 4) {
      total = (total + data.getUint32(i)) & 0xffffffff;
    }
    return total;
  }

  data.setUint32(entry + 4, sum(start, length));
  data.setUint32(head + 8, 0xb1b0afba - sum(0, data.lengthInBytes));
  _reject(
    'malformed $tag fields with valid checksums',
    data.buffer.asUint8List(),
  );
}

void verifyBundledExamples() {
  final lora = File('assets/fonts/Lora.ttf').readAsBytesSync();
  final result = verifyTypeface(lora);
  _expect(result.name.contains('Lora'), 'Missing font family');
  _expect(result.size == lora.length, 'File length changed');
  _expect(
    RegExp(r'^[0-9a-f]{64}$').hasMatch(result.digest),
    'Missing content identity',
  );
  final roboto = verifyTypeface(
    File('assets/fonts/roboto-regular.ttf').readAsBytesSync(),
  );
  _expect(
    roboto.name.contains('Roboto') && result.family != roboto.family,
    'Named faces collide',
  );
  _expect(
    ReaderFont.restore(result.encode())?.family == result.family,
    'Lost valid font',
  );
  _expect(
    ReaderFont.restore({...result.encode(), 'digest': '../a'}) == null,
    'Unsafe metadata',
  );
  _expect(
    ReaderFont.restore({...result.encode(), 'name': 'x\u202ef'}) == null,
    'Bidi override',
  );
  _reject('empty font', Uint8List(0));
  _reject('oversized font', Uint8List(ReaderFont.maxBytes + 1));
  _reject('collection', Uint8List.fromList(lora)..setAll(0, 'ttcf'.codeUnits));
  _reject('truncation', Uint8List.sublistView(lora, 0, lora.length - 16));
  _reject('invalid checksum', Uint8List.fromList(lora)..[lora.length - 6] ^= 1);
  _reject(
    'duplicate table',
    Uint8List.fromList(lora)..setRange(28, 44, lora, 12),
  );
  final offset = Uint8List.fromList(lora);
  ByteData.sublistView(offset).setUint32(20, 0xfffffff0);
  _reject('unsafe table offset', offset);
  _mutate(lora, 'head', (table) => table.setUint32(12, 0));
  _mutate(lora, 'maxp', (table) => table.setUint16(4, 0));
  _mutate(
    lora,
    'loca',
    (table) => table.setUint16(table.lengthInBytes - 2, 65535),
  );
  _mutate(lora, 'cmap', (table) => table.setUint32(8, 0xfffffff0));
  _mutate(lora, 'name', (table) => table.setUint16(4, 65535));
  _mutate(lora, 'hhea', (table) => table.setUint16(34, 0));
}

void main() => verifyBundledExamples();
