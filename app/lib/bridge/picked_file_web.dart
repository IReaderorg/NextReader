import 'dart:js_interop';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker_web/file_picker_web.dart' show FilePickerWebOptions;

import 'picked_file_upload.dart' show isPortableBackupName;
export 'picked_file_upload.dart';

Future<Never> importNamedFile({
  required String db,
  required String path,
  required String name,
}) async => throw UnsupportedError('import.deviceOnly');

@JS('URL.revokeObjectURL')
external void _releaseObjectUrl(String url);

void releaseBackupUri(Uri uri) {
  if (uri.scheme == 'blob') _releaseObjectUrl(uri.toString());
}

Future<List<PlatformFile>> pickInputFiles(List<String> extensions) async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: extensions,
    // Keep handles to the picked blobs. Only open a stream for the active book.
    // ignore: deprecated_member_use
    webOptions: const FilePickerWebOptions(withReadStream: true),
  );
  for (final file in files) {
    if (file.uri.scheme == 'blob') _releaseObjectUrl(file.uri.toString());
  }
  return files;
}

Future<PlatformFile?> pickInputFile(
  List<String>? extensions, {
  bool keepBackupUri = false,
}) async {
  final file = await FilePicker.pickFile(
    type: extensions == null ? FileType.any : FileType.custom,
    allowedExtensions: extensions,
    // This pinned plugin preloads by default. Request slices of the original
    // Blob so rejection or cancellation stops further reads at our limit.
    // ignore: deprecated_member_use
    webOptions: const FilePickerWebOptions(withReadStream: true),
  );
  // The selected Blob now backs the stream directly. No URL is needed.
  if (file != null &&
      file.uri.scheme == 'blob' &&
      !(keepBackupUri && !isPortableBackupName(file.name))) {
    _releaseObjectUrl(file.uri.toString());
  }
  return file;
}
