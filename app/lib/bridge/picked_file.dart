import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import '../features/library/domain/library.dart' show RestoreIssue;
import '../features/reader/domain/reader_backdrop.dart';
import 'picked_file_io.dart'
    if (dart.library.js_interop) 'picked_file_web.dart';

const _documents = MethodChannel('dev.nextreader.app/reader_photo');
bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Keep platform file handles here. Imports can use a path on desktop or
/// bytes in the browser. A restore always snapshots the approved content.
Future<T?> pickLibraryDocument<T>({
  required bool backup,
  String? extension,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List data) bytes,
}) async {
  if (backup && _android) {
    // The Android plugin would cache the full document before Dart can
    // enforce the size limit. Review one bounded, app-private copy instead.
    final String? path;
    try {
      path = await _documents.invokeMethod<String>('pickBackup');
    } on PlatformException catch (error, stack) {
      if (error.code != 'restore.limit') rethrow;
      Error.throwWithStackTrace(RestoreIssue.limit, stack);
    }
    if (path == null) return null;
    try {
      return await local(path);
    } finally {
      try {
        await _documents.invokeMethod<void>('releaseBackup', path);
      } on MissingPluginException {
        // The activity releases any outstanding snapshot on teardown.
      }
    }
  }
  final file = await pickInputFile(
    backup
        ? null
        : extension == null
        ? const ['txt', 'md', 'epub', 'pdf']
        : [extension],
  );
  if (file == null) return null;
  return withPickedFile(file, snapshot: backup, local: local, bytes: bytes);
}

Future<Stream<List<int>>?> _pickStream(List<String> extensions) async {
  final file = await pickInputFile(extensions);
  return file?.readAsByteStream();
}

Future<Stream<List<int>>?> pickFontStream() =>
    _pickStream(const ['ttf', 'otf']);

const maxArtworkBytes = 10 * 1024 * 1024;

Future<Stream<List<int>>?> pickReaderBackdropStream({
  bool artwork = false,
}) async {
  if (!_android) {
    final file = await pickInputFile(
      artwork
          ? const ['png', 'jpg', 'jpeg', 'webp']
          : const ['png', 'jpg', 'jpeg'],
    );
    if (file == null) return null;
    // Reject known oversized files before fetching even the first slice.
    // The store still limits streamed bytes when metadata is absent or wrong.
    if ((file.lengthSync() ?? 0) >
        (artwork ? maxArtworkBytes : ReaderBackdropStore.maxBytes)) {
      throw const BackdropFailure(
        BackdropIssue.tooLarge,
        BackdropOperation.pick,
      );
    }
    return file.readAsByteStream();
  }
  final bytes = await _documents.invokeMethod<Uint8List>(
    artwork ? 'pickArtwork' : 'pick',
  );
  return bytes == null ? null : Stream.value(bytes);
}

Future<Stream<List<int>>?> pickSubtitleStream() =>
    _pickStream(const ['vtt', 'srt', 'ass', 'ssa']);

Future<Stream<List<int>>?> pickPluginInputStream() =>
    _pickStream(const ['txt', 'md', 'json']);

Future<Stream<List<int>>?> pickPluginStream() => _pickStream(const ['json']);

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

  Future<bool> pluginResult(String filename, Uint8List bytes) {
    final mime = switch (filename) {
      'NextReader.txt' || 'NextReader.srt' => 'text/plain',
      'NextReader.md' => 'text/markdown',
      'NextReader.vtt' => 'text/vtt',
      'NextReader.json' => 'application/json',
      _ => throw ArgumentError.value(filename, 'filename'),
    };
    return _write(filename, mime, bytes);
  }

  Future<bool> _write(String name, String mime, Uint8List bytes) async {
    final uri = await _save(fileName: name, bytes: bytes, mimeType: mime);
    return _browser || uri != null;
  }

  Future<bool> artwork(Uint8List bytes) =>
      _write('NextReader-art.png', 'image/png', bytes);

  Future<bool> backup(Uint8List bytes) {
    final date = DateTime.now().toIso8601String().substring(0, 10);
    return _write('NextReader-$date.nrb', 'application/octet-stream', bytes);
  }

  Future<bool> epub(String title, Uint8List bytes) {
    final name = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    return _write('$name.epub', 'application/epub+zip', bytes);
  }
}
