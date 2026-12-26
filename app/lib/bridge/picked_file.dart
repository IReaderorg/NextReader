import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import '../features/library/domain/library.dart'
    show BatchBookImporter, Book, BookImportFailure, BookImportIssue, PickedBooks, RestoreIssue;
import '../features/reader/domain/reader_backdrop.dart';
import 'picked_file_upload.dart' show maxPickedDocumentBytes;
import 'picked_file_io.dart'
    if (dart.library.js_interop) 'picked_file_web.dart';

const _bookExtensions = ['txt', 'md', 'epub', 'pdf', 'cbz'];
const _documents = MethodChannel('dev.nextreader.app/reader_photo');
bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Keep the entire selection local to the picker. In particular, don't copy
/// every file into the Android cache or read every browser Blob up front.
Future<PickedBooks?> pickLibraryBooks({
  required Future<Book> Function(String path) local,
  required Future<Book> Function(String path, String name) staged,
  required Future<Book> Function(String name, Uint8List data) bytes,
  required Future<Book?> Function() single,
}) async {
  if (!_android) {
    final files = await pickInputFiles(_bookExtensions);
    if (files.isEmpty) return null;
    if (files.length > BatchBookImporter.maxFiles) {
      throw const BookImportFailure(BookImportIssue.countLimit, 'book.countLimit');
    }
    final pending = List<PlatformFile?>.of(files);
    return (
      count: files.length,
      displayName: (index) => pending[index]?.name,
      importAt: (index, current) async {
        final file = pending[index];
        if (file == null || !current()) return null;
        if ((file.lengthSync() ?? 0) > maxPickedDocumentBytes) {
          throw const BookImportFailure(BookImportIssue.fileLimit, 'book.limit');
        }
        return withPickedFile<Book?>(
          file,
          snapshot: false,
          local: (path) async => current() ? await local(path) : null,
          bytes: (name, data) async => current() ? await bytes(name, data) : null,
        );
      },
      release: () async => pending.clear(),
    );
  }
  final Map<String, Object>? batch;
  try {
    batch = await _documents.invokeMapMethod<String, Object>('pickBooks');
  } on MissingPluginException {
    // Older Android hosts still own the original, bounded single-file picker.
    return (
      count: 1,
      displayName: (_) => null,
      importAt: (_, current) async => current() ? await single() : null,
      release: () async {},
    );
  } on PlatformException catch (error, stack) {
    if (error.code != 'book.countLimit') rethrow;
    Error.throwWithStackTrace(BookImportFailure(BookImportIssue.countLimit, error), stack);
  }
  if (batch == null) return null;
  final token = batch['token'];
  final count = batch['count'];
  if (token is! String || token.isEmpty) throw const FormatException('book.invalid');
  final names = <int, String>{};
  var closed = false;
  Future<void> release() async {
    if (closed) return;
    closed = true;
    names.clear();
    try {
      await _documents.invokeMethod<void>('endBooks', token);
    } on MissingPluginException {
      // The activity also owns and releases its transient selection.
    }
  }

  if (count is! int || count < 1 || count > BatchBookImporter.maxFiles) {
    await release();
    throw const FormatException('book.invalid');
  }
  return (
    count: count,
    displayName: (index) => names[index],
    importAt: (index, current) async {
      if (closed || !current()) return null;
      final Map<String, String>? selection;
      try {
        selection = await _documents.invokeMapMethod<String, String>(
          'stageBook', {'token': token, 'index': index},
        );
      } on PlatformException catch (error, stack) {
        if (error.code != 'book.limit') rethrow;
        Error.throwWithStackTrace(BookImportFailure(BookImportIssue.fileLimit, error), stack);
      }
      if (selection == null) return null;
      final path = selection['path'];
      if (path == null) throw const FormatException('book.invalid');
      try {
        final name = selection['name'];
        if (name == null) throw const FormatException('book.invalid');
        names[index] = name;
        if (closed || !current()) return null;
        return await staged(path, name);
      } finally {
        try {
          await _documents.invokeMethod<void>('releaseBook', path);
        } on MissingPluginException {
          // Teardown owns the snapshot when the activity has gone away.
        }
      }
    },
    release: release,
  );
}

/// Keep platform file handles here. Imports can use a path on desktop or
/// bytes in the browser. A restore always snapshots the approved content.
Future<T?> pickLibraryDocument<T>({
  required bool backup,
  String? extension,
  required Future<T> Function(String path) local,
  Future<T> Function(String path, String displayName)? stagedBook,
  required Future<T> Function(String name, Uint8List data) bytes,
}) async {
  if (_android && !backup && stagedBook != null) {
    // Android's MIME map can omit CBZ. Let the system select a document,
    // copy it on a bounded worker, and give Rust an app-private file handle.
    final Map<String, String>? selected;
    try {
      selected = await _documents.invokeMapMethod<String, String>(
        'pickBook', extension,
      );
    } on PlatformException catch (error, stack) {
      if (error.code != 'book.limit') rethrow;
      Error.throwWithStackTrace(BookImportFailure(BookImportIssue.fileLimit, error), stack);
    }
    final path = selected?['path'];
    if (path == null) return null;
    try {
      final name = selected?['name'];
      if (name == null) throw const FormatException('import.invalid');
      return await stagedBook(path, name);
    } finally {
      try {
        await _documents.invokeMethod<void>('releaseBook', path);
      } on MissingPluginException {
        // The activity releases any outstanding snapshot on teardown.
      }
    }
  }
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
        ? _bookExtensions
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
    // Older engines return the original suggested filename. Only allow
    // known export formats and supply a local name for the save dialog.
    final (name, mime) = switch (filename) {
      'NextReader.txt' || 'Omnira.txt' => ('Omnira.txt', 'text/plain'),
      'NextReader.srt' || 'Omnira.srt' => ('Omnira.srt', 'text/plain'),
      'NextReader.md' || 'Omnira.md' => ('Omnira.md', 'text/markdown'),
      'NextReader.vtt' || 'Omnira.vtt' => ('Omnira.vtt', 'text/vtt'),
      'NextReader.json' || 'Omnira.json' => ('Omnira.json', 'application/json'),
      _ => throw ArgumentError.value(filename, 'filename'),
    };
    return _write(name, mime, bytes);
  }

  Future<bool> _write(String name, String mime, Uint8List bytes) async {
    final uri = await _save(fileName: name, bytes: bytes, mimeType: mime);
    return _browser || uri != null;
  }

  Future<bool> artwork(Uint8List bytes) =>
      _write('Omnira-art.png', 'image/png', bytes);

  Future<bool> backup(Uint8List bytes) {
    final date = DateTime.now().toIso8601String().substring(0, 10);
    return _write('Omnira-$date.nrb', 'application/octet-stream', bytes);
  }

  Future<bool> epub(String title, Uint8List bytes) {
    final name = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    return _write('$name.epub', 'application/epub+zip', bytes);
  }
}
