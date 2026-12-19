import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'picked_file_io.dart'
    if (dart.library.js_interop) 'picked_file_web.dart';

/// Keep platform file handles here. Imports can use a path on desktop or
/// bytes in the browser. A restore always snapshots the approved content.
Future<T?> pickLibraryDocument<T>({
  required bool backup,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List data) bytes,
}) async {
  final file = backup
      ? await FilePicker.pickFile()
      : await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: const ['txt', 'md', 'epub', 'pdf'],
        );
  if (file == null) return null;
  return withPickedFile(file, snapshot: backup, local: local, bytes: bytes);
}

Future<Stream<List<int>>?> _pickStream(List<String> extensions) async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: extensions,
  );
  return file?.readAsByteStream();
}

Future<Stream<List<int>>?> pickFontStream() =>
    _pickStream(const ['ttf', 'otf']);

Future<Stream<List<int>>?> pickSourceStream() => _pickStream(const ['wasm']);

Future<Uri?> pickBackupDirectory() => FilePicker.pickDirectory();

typedef SaveFile = Future<Uri?> Function({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
});

/// The browser's default download returns no URI. A null result from a
/// native save dialog means the user cancelled. Both must await the write.
final class DocumentSaver {
  const DocumentSaver({
    this._save = FilePicker.saveFile,
    this._browser = kIsWeb,
  });

  final SaveFile _save;
  final bool _browser;

  Future<bool> _write(String name, String mime, Uint8List bytes) async {
    final uri = await _save(fileName: name, bytes: bytes, mimeType: mime);
    return _browser || uri != null;
  }

  Future<bool> backup(Uint8List bytes) {
    final date = DateTime.now().toIso8601String().substring(0, 10);
    return _write('NextReader-$date.nrb', 'application/octet-stream', bytes);
  }

  Future<bool> epub(String title, Uint8List bytes) {
    final name = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    return _write('$name.epub', 'application/epub+zip', bytes);
  }
}
