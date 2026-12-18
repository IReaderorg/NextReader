import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// The browser has no filesystem path, so picked bytes are uploaded directly to
/// nextreader-server, which imports or restores them server-side.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  const limit = 128 * 1024 * 1024;
  final builder = BytesBuilder(copy: false);
  await for (final part in file.readAsByteStream()) {
    if (builder.length + part.length > limit) {
      throw const FormatException('File exceeds 128 MiB.');
    }
    builder.add(part);
  }
  return bytes(file.name, builder.takeBytes());
}
