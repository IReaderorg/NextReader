import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../features/library/domain/library.dart' show RestoreIssue;
import '../shared/data/bounded_bytes.dart';

const maxPickedDocumentBytes = 128 * 1024 * 1024;

/// Preserve the format hint without trusting a provider's path or name.
String backupSnapshotName(String name) =>
    name.toLowerCase().endsWith('.nrb') ? 'snapshot.nrb' : 'snapshot.backup';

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
    maxBytes: maxPickedDocumentBytes,
    overflow: snapshot
        ? RestoreIssue.limit
        : const FormatException('File exceeds 128 MiB.'),
  );
  return bytes(file.name, data);
}
