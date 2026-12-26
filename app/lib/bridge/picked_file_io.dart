import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../features/library/domain/library.dart' show RestoreIssue;
import 'picked_file_upload.dart'
    show
        backupSnapshotName,
        documentChunks,
        maxPickedDocumentBytes,
        pickedBookTooLarge;

Future<PlatformFile?> pickInputFile(List<String>? extensions) =>
    FilePicker.pickFile(
      type: extensions == null ? FileType.any : FileType.custom,
      allowedExtensions: extensions,
    );

Future<List<PlatformFile>> pickInputFiles(List<String> extensions) =>
    FilePicker.pickFiles(type: FileType.custom, allowedExtensions: extensions);

/// Give [local] a stable copy for review, or the original import path.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  bool Function()? current,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  final source = file.path;
  if (!snapshot && source != null && !source.startsWith('content:')) {
    return local(source);
  }
  final temp = await (await getTemporaryDirectory()).createTemp('book-');
  try {
    final original = path
        .basename(file.name)
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    if (original.isEmpty || original == '.' || original == '..') {
      throw const FormatException('Invalid file name.');
    }
    final safeName = snapshot ? backupSnapshotName(original) : original;
    final copy = File(path.join(temp.path, safeName));
    var total = 0;
    await documentChunks(file, current)
        .map<List<int>>((part) {
          total += part.length;
          if (total > maxPickedDocumentBytes) {
            if (snapshot) throw RestoreIssue.limit;
            throw pickedBookTooLarge;
          }
          return part;
        })
        .pipe(copy.openWrite());
    return await local(copy.path);
  } finally {
    await temp.delete(recursive: true);
  }
}
