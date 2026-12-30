import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../features/library/domain/library.dart'
    show BookImportFailure, BookImportIssue, RestoreIssue;
import '../shared/data/bounded_bytes.dart';

const maxPickedDocumentBytes = 128 * 1024 * 1024;
const maxLegacyBackupBytes = 2048 * 1024 * 1024;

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

/// A closed provider stream can still be short. Check again after the final
/// asynchronous read, before handing a snapshot to review or upload.
void finishDocumentRead(bool Function()? current, int? expected, int received) {
  if (current != null && !current()) throw const DocumentReadCancelled();
  if (expected != null && expected > 0 && received != expected) {
    throw RestoreIssue.storage;
  }
}

final _backupUpload = Object();

/// Both preview and checked upload open the original browser Blob. Before a
/// POST there is no server job for cancellation to reach. Keep this check
/// scoped to the picker that launched the asynchronous read.
Future<T?> withPickedBackupBlob<T>(
  PlatformFile file, {
  bool Function()? current,
  required Future<T> Function(String path) local,
  required void Function(Uri uri) release,
}) async {
  final uri = file.uri;
  String? selected = uri.toString();
  var cancelled = false;
  try {
    if (current != null && !current()) return null;
    if (uri.scheme != 'blob') throw RestoreIssue.storage;
    final expected = file.lengthSync();
    if (expected != null && expected > maxLegacyBackupBytes) {
      throw RestoreIssue.limit;
    }
    void check(String path, int received) {
      if (path != selected) throw RestoreIssue.storage;
      try {
        finishDocumentRead(current, expected, received);
      } on DocumentReadCancelled {
        cancelled = true;
        rethrow;
      }
    }

    return await runZoned(
      () => local(uri.toString()),
      zoneValues: {_backupUpload: check},
    );
  } on RestoreIssue catch (issue) {
    // The RPC adapter translates fetch failures to storage. Only a refusal
    // here, before sending, can safely be treated as a cancelled restore.
    if (cancelled && issue == RestoreIssue.storage) return null;
    rethrow;
  } finally {
    selected = null;
    release(uri);
  }
}

void checkBackupUpload(String path, int received) {
  final check = Zone.current[_backupUpload] as void Function(String, int)?;
  if (check == null) throw RestoreIssue.storage;
  check(path, received);
}

/// The browser has no filesystem path, so picked bytes are uploaded directly to
/// omnira-server, which imports or restores them server-side.
Future<T> withPickedFile<T>(
  PlatformFile file, {
  required bool snapshot,
  bool Function()? current,
  void Function(int? percent)? backupProgress,
  required Future<T> Function(String path) local,
  required Future<T> Function(String name, Uint8List bytes) bytes,
}) async {
  if (current != null && !current()) throw const DocumentReadCancelled();
  final expected = snapshot ? file.lengthSync() : null;
  if (expected != null && expected > maxPickedDocumentBytes) {
    throw RestoreIssue.limit;
  }
  final data = await readBoundedBytes(
    documentChunks(file, current),
    maxBytes: maxPickedDocumentBytes,
    overflow: snapshot ? RestoreIssue.limit : pickedBookTooLarge,
  );
  finishDocumentRead(current, expected, data.length);
  return bytes(snapshot ? backupSnapshotName(file.name) : file.name, data);
}
