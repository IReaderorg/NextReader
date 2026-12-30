import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import '../features/library/domain/library.dart'
    show
        BatchBookImporter,
        Book,
        BookImportFailure,
        BookImportIssue,
        PickedBooks,
        RestoreIssue;
import '../features/reader/domain/reader_backdrop.dart';
import 'picked_file_upload.dart'
    show
        DocumentReadCancelled,
        maxPickedDocumentBytes,
        pickedBookTooLarge,
        isPortableBackupName,
        withPickedBackupBlob;
import 'picked_file_io.dart'
    if (dart.library.js_interop) 'picked_file_web.dart';

const _bookExtensions = ['txt', 'md', 'epub', 'pdf', 'cbz'];
const _documents = MethodChannel('dev.omnira.app/reader_photo');
bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Android also disposes the owned snapshot on activity teardown. A stale
/// token or a disconnected channel here must not mask a completed import,
/// or replace the original error with a cleanup error.
Future<void> _releaseDocument(String method, String handle) async {
  try {
    await _documents.invokeMethod<void>(method, handle);
  } on MissingPluginException {
    // The activity no longer owns an active document channel.
  } on PlatformException {
    // Handles are local to the activity. Never retry against another session.
  }
}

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
      throw const BookImportFailure(
        BookImportIssue.countLimit,
        'book.countLimit',
      );
    }
    final pending = List<PlatformFile?>.of(files);
    final names = [for (final file in files) file.name];
    var closed = false;
    return (
      count: pending.length,
      displayName: (int index) => closed ? null : names[index],
      importAt: (int index, bool Function() current) async {
        bool active() => !closed && current();
        if (!active()) return null;
        final file = pending[index];
        if (file == null) return null;
        // The current invocation now owns this handle. Avoid retaining each
        // finished Blob until the last book in a batch has been read.
        pending[index] = null;
        if ((file.lengthSync() ?? 0) > maxPickedDocumentBytes) {
          throw pickedBookTooLarge;
        }
        try {
          return await withPickedFile<Book?>(
            file,
            snapshot: false,
            current: active,
            local: (path) async => active() ? await local(path) : null,
            bytes: (name, data) async =>
                active() ? await bytes(name, data) : null,
          );
        } on DocumentReadCancelled {
          return null;
        }
      },
      release: () async {
        closed = true;
        pending.clear();
        names.clear();
      },
    );
  }
  final Map<String, Object>? batch;
  try {
    batch = await _documents.invokeMapMethod<String, Object>('pickBooks');
  } on MissingPluginException {
    // Older Android hosts still own the original, bounded single-file picker.
    return (
      count: 1,
      displayName: (int _) => null,
      importAt: (int _, bool Function() current) async =>
          current() ? await single() : null,
      release: () async {},
    );
  } on PlatformException catch (error, stack) {
    if (error.code != 'book.countLimit') rethrow;
    Error.throwWithStackTrace(
      BookImportFailure(BookImportIssue.countLimit, error),
      stack,
    );
  }
  if (batch == null) return null;
  final token = batch['token'];
  final count = batch['count'];
  if (token is! String || token.isEmpty) {
    throw const FormatException('book.invalid');
  }
  final names = <int, String>{};
  var closed = false;
  Future<void> release() async {
    if (closed) return;
    closed = true;
    names.clear();
    await _releaseDocument('endBooks', token);
  }

  if (count is! int || count < 1 || count > BatchBookImporter.maxFiles) {
    await release();
    throw const FormatException('book.invalid');
  }
  return (
    count: count,
    displayName: (int index) => names[index],
    importAt: (int index, bool Function() current) async {
      if (closed || !current()) return null;
      final Map<String, String>? selection;
      try {
        selection = await _documents.invokeMapMethod<String, String>(
          'stageBook',
          {'token': token, 'index': index},
        );
      } on PlatformException catch (error, stack) {
        if (error.code != 'book.limit') rethrow;
        Error.throwWithStackTrace(
          BookImportFailure(BookImportIssue.fileLimit, error),
          stack,
        );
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
        await _releaseDocument('releaseBook', path);
      }
    },
    release: release,
  );
}

Future<void> cancelBackupSelection(String operationId) async {
  if (_android) await _releaseDocument('cancelBackup', operationId);
}

/// Keep platform file handles here. Imports can use a path on desktop or
/// bytes in the browser. A restore always snapshots the approved content.
Future<T?> pickLibraryDocument<T>({
  required bool backup,
  String? operationId,
  bool Function()? current,
  void Function(int? percent)? backupProgress,
  String? extension,
  required Future<T> Function(String path) local,
  Future<T> Function(String path, String displayName)? stagedBook,
  required Future<T> Function(String name, Uint8List data) bytes,
}) async {
  if (backup && current != null && !current()) return null;
  if (_android && !backup && stagedBook != null) {
    // Android's MIME map can omit CBZ. Let the system select a document,
    // copy it on a bounded worker, and give Rust an app-private file handle.
    final Map<String, String>? selected;
    try {
      selected = await _documents.invokeMapMethod<String, String>(
        'pickBook',
        extension,
      );
    } on PlatformException catch (error, stack) {
      if (error.code != 'book.limit') rethrow;
      Error.throwWithStackTrace(
        BookImportFailure(BookImportIssue.fileLimit, error),
        stack,
      );
    }
    final path = selected?['path'];
    if (path == null) return null;
    try {
      final name = selected?['name'];
      if (name == null) throw const FormatException('import.invalid');
      return await stagedBook(path, name);
    } finally {
      await _releaseDocument('releaseBook', path);
    }
  }
  if (backup && _android) {
    // The Android plugin would cache the full document before Dart can
    // enforce the size limit. Review one bounded, app-private copy instead.
    final String? path;
    try {
      path = await _documents.invokeMethod<String>('pickBackup', operationId);
    } on PlatformException catch (error, stack) {
      if (error.code == 'restore.storage') {
        Error.throwWithStackTrace(RestoreIssue.storage, stack);
      }
      if (error.code != 'restore.limit') rethrow;
      Error.throwWithStackTrace(RestoreIssue.limit, stack);
    }
    if (path == null) return null;
    try {
      if (current != null && !current()) return null;
      return await local(path);
    } finally {
      await _releaseDocument('releaseBackup', path);
    }
  }
  final blob = kIsWeb && backup && operationId != null;
  final file = await pickInputFile(
    backup
        ? null
        : extension == null
        ? _bookExtensions
        : [extension],
    keepBackupUri: blob,
  );
  if (file == null) return null;
  if (blob && !isPortableBackupName(file.name)) {
    return withPickedBackupBlob(
      file,
      current: current,
      local: local,
      release: releaseBackupUri,
    );
  }
  return withPickedFile(
    file,
    snapshot: backup,
    current: current,
    backupProgress: backupProgress,
    local: local,
    bytes: bytes,
  );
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
      'Omnira.txt' => ('Omnira.txt', 'text/plain'),
      'Omnira.srt' => ('Omnira.srt', 'text/plain'),
      'Omnira.md' => ('Omnira.md', 'text/markdown'),
      'Omnira.vtt' => ('Omnira.vtt', 'text/vtt'),
      'Omnira.json' => ('Omnira.json', 'application/json'),
      _ => throw ArgumentError.value(filename, 'filename'),
    };
    return _write(name, mime, bytes);
  }

  Future<bool> _write(String name, String mime, Uint8List bytes) async {
    final uri = await _save(fileName: name, bytes: bytes, mimeType: mime);
    return _browser || uri != null;
  }

  Future<bool> notebook(Uint8List bytes, {required bool markdown}) => markdown
      ? _write('Omnira-notebook.md', 'text/markdown', bytes)
      : _write('Omnira-notebook.txt', 'text/plain', bytes);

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
