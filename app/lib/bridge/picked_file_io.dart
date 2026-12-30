import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../features/library/domain/library.dart' show RestoreIssue;
import 'picked_file_upload.dart'
    show
        DocumentReadCancelled,
        backupSnapshotName,
        documentChunks,
        finishDocumentRead,
        maxLegacyBackupBytes,
        isPortableBackupName,
        maxPickedDocumentBytes,
        pickedBookTooLarge;

Future<PlatformFile?> pickInputFile(
  List<String>? extensions, {
  bool keepBackupUri = false,
}) => FilePicker.pickFile(
  type: extensions == null ? FileType.any : FileType.custom,
  allowedExtensions: extensions,
);

void releaseBackupUri(Uri uri) {}

Future<List<PlatformFile>> pickInputFiles(List<String> extensions) =>
    FilePicker.pickFiles(type: FileType.custom, allowedExtensions: extensions);

/// Give [local] a stable copy for review, or the original import path.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  bool Function()? current,
  void Function(int? percent)? backupProgress,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  if (current != null && !current()) throw const DocumentReadCancelled();
  final source = file.path;
  if (!snapshot && source != null && !source.startsWith('content:')) {
    return local(source);
  }
  Directory? temp;
  try {
    temp = await (await getTemporaryDirectory()).createTemp('book-');
    if (current != null && !current()) throw const DocumentReadCancelled();
    final original = path
        .basename(file.name)
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    if (original.isEmpty || original == '.' || original == '..') {
      throw const FormatException('Invalid file name.');
    }
    final safeName = snapshot ? backupSnapshotName(original) : original;
    final copy = File(path.join(temp.path, safeName));
    final legacy = snapshot && !isPortableBackupName(original);
    final limit = legacy ? maxLegacyBackupBytes : maxPickedDocumentBytes;
    final expected = snapshot ? file.lengthSync() : null;
    if (expected != null && expected > limit) throw RestoreIssue.limit;
    var total = 0;
    int? reported;
    final chunks = documentChunks(file, current).map<List<int>>((part) {
      total += part.length;
      if (total > limit) {
        if (snapshot) throw RestoreIssue.limit;
        throw pickedBookTooLarge;
      }
      if (backupProgress != null && expected != null && total < expected) {
        final percent = total * 100 ~/ expected;
        if (reported != percent) backupProgress(reported = percent);
      }
      return part;
    });
    if (snapshot) {
      // A failing file sink can signal its error while close is still pending.
      // Release the handle before deleting even an interrupted private copy.
      final output = await copy.open(mode: FileMode.write);
      var complete = false;
      try {
        await for (final chunk in chunks) {
          await output.writeFrom(chunk);
        }
        complete = true;
      } finally {
        try {
          await output.close();
        } on FileSystemException {
          // Only a previously successful copy can fail for the first time here.
          if (complete) rethrow;
        }
      }
    } else {
      await chunks.pipe(copy.openWrite());
    }
    finishDocumentRead(current, expected, total);
    // The last chunk can fill the volume. Only a closed, complete snapshot
    // may report 100%, and the callback can itself cancel the selection.
    if (backupProgress != null && expected != null && expected > 0) {
      backupProgress(100);
      if (current != null && !current()) throw const DocumentReadCancelled();
    }
    return await local(copy.path);
  } on MissingPlatformDirectoryException catch (_, stack) {
    if (!snapshot) rethrow;
    Error.throwWithStackTrace(RestoreIssue.storage, stack);
  } on FileSystemException catch (_, stack) {
    if (!snapshot) rethrow;
    Error.throwWithStackTrace(RestoreIssue.storage, stack);
  } finally {
    try {
      await temp?.delete(recursive: true);
    } on PathNotFoundException {
      // The temporary copy was already evicted. Keep the review's result.
    }
  }
}
