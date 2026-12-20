import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker_web/file_picker_web.dart' show FilePickerWebOptions;

import '../shared/data/bounded_bytes.dart';

@JS('URL.revokeObjectURL')
external void _releaseObjectUrl(String url);

Future<PlatformFile?> pickInputFile(List<String>? extensions) async {
  final file = await FilePicker.pickFile(
    type: extensions == null ? FileType.any : FileType.custom,
    allowedExtensions: extensions,
    // This pinned plugin preloads by default. Request slices of the original
    // Blob so rejection or cancellation stops further reads at our limit.
    // ignore: deprecated_member_use
    webOptions: const FilePickerWebOptions(withReadStream: true),
  );
  // The selected Blob now backs the stream directly. No URL is needed.
  if (file != null && file.uri.scheme == 'blob') {
    _releaseObjectUrl(file.uri.toString());
  }
  return file;
}

/// The browser has no filesystem path, so picked bytes are uploaded directly to
/// nextreader-server, which imports or restores them server-side.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  final data = await readBoundedBytes(
    file.readAsByteStream(),
    maxBytes: 128 * 1024 * 1024,
    overflow: const FormatException('File exceeds 128 MiB.'),
  );
  return bytes(file.name, data);
}
