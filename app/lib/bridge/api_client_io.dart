// Native implementation of the engine API surface (FFI) plus helpers shared
// with the web client (upload-based import/restore).

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../features/library/domain/library.dart' show RestoreIssue;
import 'generated/api.dart';
import 'generated/data/restore.dart' as restore_wire;
import 'generated/domain.dart' as wire;
import 'generated/domain/storage.dart' as storage_wire;
import 'picked_file_upload.dart'
    show
        backupSnapshotName,
        maxPickedDocumentBytes,
        maxLegacyBackupBytes,
        isPortableBackupName;

export 'generated/api.dart';

String? get readerPaperOrigin => 'native';

Future<T> _withTempFile<T>(
  String name,
  List<int> bytes,
  Future<T> Function(String path) use, {
  bool snapshot = true,
}) async {
  final temp = await (await getTemporaryDirectory()).createTemp('omnira-');
  try {
    // The caller can change its byte list while reviewing. Check the actual
    // upload again immediately before staging each preview or checked apply.
    if (snapshot &&
        bytes.length >
            (isPortableBackupName(name)
                ? maxPickedDocumentBytes
                : maxLegacyBackupBytes)) {
      throw RestoreIssue.limit;
    }
    final safe = snapshot
        ? backupSnapshotName(name)
        : path.basename(name).replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final file = File(path.join(temp.path, safe.isEmpty ? 'upload.bin' : safe));
    await file.writeAsBytes(bytes, flush: true);
    return await use(file.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

Future<wire.BookSummary> importUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => importFile(db: db, path: file),
  snapshot: false,
);

Future<restore_wire.RestoreReport> restoreBackupUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required bool apply,
}) => _withTempFile(
  name,
  bytes,
  (file) => restoreBackup(db: db, path: file, apply: apply),
);

Future<restore_wire.RestorePreview> restoreBackupPreviewUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => restoreBackupPreview(db: db, path: file),
);

Future<storage_wire.LibraryClearReview> storageClearBooksUpload({
  required String db,
  required String name,
  required List<int> bytes,
  String? previewId,
}) => _withTempFile(
  name,
  bytes,
  (file) => storageClearBooks(db: db, path: file, previewId: previewId),
);

Future<restore_wire.RestoreReport> restoreBackupCheckedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
}) => _withTempFile(
  name,
  bytes,
  (file) => restoreBackupChecked(db: db, path: file, previewId: previewId),
);

Future<restore_wire.LegacyRecoveryOptions> recoverPortableOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverPortableOptions(db: db, path: file),
);

Future<restore_wire.LegacyRecoveryReview> recoverPortableSelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverPortableSelected(
    db: db,
    path: file,
    previewId: previewId,
    slots: slots,
  ),
);

Future<restore_wire.LegacyRecoveryOptions>
recoverPortableIllustratedOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverPortableIllustratedOptions(db: db, path: file),
);

Future<restore_wire.LegacyRecoveryReview>
recoverPortableIllustratedSelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverPortableIllustratedSelected(
    db: db,
    path: file,
    previewId: previewId,
    slots: slots,
  ),
);

Future<restore_wire.LegacyRecoveryReview> recoverLegacyPreviewUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverLegacyPreview(db: db, path: file),
);

Future<restore_wire.LegacyRecoveryOptions> recoverLegacyOptionsUpload({
  required String db,
  required String name,
  required List<int> bytes,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverLegacyOptions(db: db, path: file),
);

Future<restore_wire.LegacyRecoveryReview> recoverLegacySelectedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
  required Uint32List slots,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverLegacySelected(
    db: db,
    path: file,
    previewId: previewId,
    slots: slots,
  ),
);

Future<restore_wire.LegacyRecoveryReview> recoverLegacyCheckedUpload({
  required String db,
  required String name,
  required List<int> bytes,
  required String previewId,
}) => _withTempFile(
  name,
  bytes,
  (file) => recoverLegacyChecked(db: db, path: file, previewId: previewId),
);
