import 'dart:typed_data';

import '../domain/source.dart';

const maxCoverBytes = 4 * 1024 * 1024;

Uint8List checkCover(Uint8List data, String? type) {
  final magic = switch (type?.split(';').first.trim().toLowerCase()) {
    'image/jpeg' => const [255, 216, 255],
    'image/png' => const [137, 80, 78, 71, 13, 10, 26, 10],
    _ => const <int>[],
  };
  if (magic.isEmpty ||
      data.length < magic.length ||
      magic.indexed.any((e) => data[e.$1] != e.$2)) {
    throw const SourceFailure('Use a JPEG or PNG cover.');
  }
  return data;
}
