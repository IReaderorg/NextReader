import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../features/library/domain/library.dart'
    show BookImportFailure, BookImportIssue, RestoreIssue;
import '../shared/data/bounded_bytes.dart';

const maxPickedDocumentBytes = 128 * 1024 * 1024;

/// Interrupt a picker stream before accumulating or uploading another slice.
/// The previously imported documents stay in the local library.
final class DocumentReadCancelled implements Exception {
  const DocumentReadCancelled();
}

Stream<Uint8List> documentChunks(PlatformFile file, bool Function()? current) {
  final stream = file.readAsByteStream();
  if (current == null) return stream;
  return stream.map((chunk) {
    if (!current()) throw const DocumentReadCancelled();
    return chunk;
  });
}

const pickedBookTooLarge = BookImportFailure(
  BookImportIssue.fileLimit,
  'book.limit',
);

/// Preserve the format hint without trusting a provider's path or name.
bool isPortableBackupName(String name) => name.toLowerCase().endsWith('.nrb');

String backupSnapshotName(String name) =>
    isPortableBackupName(name) ? 'snapshot.nrb' : 'snapshot.backup';

/// The browser has no filesystem path, so picked bytes are uploaded directly to
/// nextreader-server, which imports or restores them server-side.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  bool Function()? current,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  final data = await readBoundedBytes(
    documentChunks(file, current),
    maxBytes: maxPickedDocumentBytes,
    overflow: snapshot
        ? RestoreIssue.limit
        : pickedBookTooLarge,
  );
  return bytes(file.name, data);
}
