import 'dart:js_interop';
import 'dart:typed_data';

import '../picked_file_upload.dart'
    show checkBackupUpload, maxLegacyBackupBytes;

@JS('fetch')
external JSPromise<_Response> _fetch(String url, JSAny options);

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external _Blob(JSArray<JSAny> parts);
  external int get size;
}

extension type _Response._(JSObject _) implements JSObject {
  external int get status;
  external JSPromise<_Blob> blob();
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

/// The picker owns a blob: URL for the original File through both attempts.
/// Let the browser chain it to the small document header. A redirect must
/// never replay an approved write or forward a private archive elsewhere.
Future<Uint8List> uploadBackupBlob(
  String baseUrl,
  String uri,
  Uint8List header,
) async {
  final origin = Uri.tryParse(baseUrl);
  if (origin == null ||
      !const {'http', 'https'}.contains(origin.scheme) ||
      !const {'127.0.0.1', 'localhost', '::1'}.contains(origin.host) ||
      origin.origin != baseUrl ||
      !uri.startsWith('blob:${Uri.base.origin}/')) {
    throw const FormatException('transfer.invalid');
  }
  final selected = await _fetch(uri, {'redirect': 'error'}.jsify()!).toDart;
  if (selected.status != 200) throw const FormatException('transfer.storage');
  final file = await selected.blob().toDart;
  if (file.size <= 0 || file.size > maxLegacyBackupBytes) {
    throw const FormatException('transfer.limit');
  }
  checkBackupUpload(uri, file.size);
  final upload = _Blob(<JSAny>[header.toJS, file].toJS);
  final response = await _fetch(
    '$baseUrl/rpc',
    {
      'method': 'POST',
      'headers': {'content-type': 'application/vnd.omnira.document.v1'},
      'redirect': 'error',
      'body': upload,
    }.jsify()!,
  ).toDart;
  if (response.status != 200) throw const FormatException('transfer.invalid');
  return (await response.arrayBuffer().toDart).toDart.asUint8List();
}
