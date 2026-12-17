import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../../../shared/data/bounded_bytes.dart';
import '../../domain/source.dart';
import '../js_worker/codec.dart' show publicEndpoint;
import '../js_worker/network.dart' show readPinnedDocument;
import 'verification.dart';

typedef ScriptPage = ({
  int status,
  String? location,
  String? type,
  String? encoding,
  int length,
  Stream<List<int>> body,
});
typedef ReadScriptPage = Future<Uint8List?> Function(ScriptPage page);
typedef VisitScriptPage = Future<Uint8List?> Function(
  Uri url,
  Duration timeout,
  ReadScriptPage read,
);

Future<Uint8List?> visitScriptPage(
  Uri url,
  Duration timeout,
  ReadScriptPage read,
) => readPinnedDocument(
  url,
  timeout,
  (response) => read((
    status: response.statusCode,
    location: response.headers.value(HttpHeaders.locationHeader),
    type: response.headers.value(HttpHeaders.contentTypeHeader),
    encoding: response.headers.value(HttpHeaders.contentEncodingHeader),
    length: response.contentLength,
    body: response,
  )),
);

const _types = {
  'application/javascript',
  'text/javascript',
  'application/x-javascript',
  'application/ecmascript',
  'text/ecmascript',
  'text/plain',
};

void _validateHeaders(ScriptPage page) {
  if (page.status != 200) {
    throw SourceFailure('The publisher returned HTTP ${page.status}.');
  }
  if (page.type == null ||
      page.length > ScriptIdentity.maxBytes ||
      (page.encoding != null && page.encoding!.toLowerCase() != 'identity')) {
    throw badScript;
  }
  final type = ContentType.parse(page.type!);
  final charset = type.charset?.toLowerCase();
  if (!_types.contains(type.mimeType.toLowerCase()) ||
      charset != null && charset != 'utf-8' && charset != 'utf8') {
    throw badScript;
  }
}

Future<Uint8List> downloadScript(Uri requested, VisitScriptPage visit) async {
  final clock = Stopwatch()..start();
  const total = Duration(seconds: 18);
  final seen = <Uri>{};
  try {
    final original = publicEndpoint(requested.toString());
    var current = original;
    while (seen.length <= 3 && seen.add(current)) {
      final remaining = total - clock.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('deadline');
      Uri? redirect;
      final bytes = await visit(current, remaining, (page) async {
        if (const {301, 302, 303, 307, 308}.contains(page.status)) {
          final location = page.location;
          if (location == null || location.isEmpty || location.length > 4096) {
            throw badScript;
          }
          final next = sourceUrl(location, base: current, origin: original);
          redirect = publicEndpoint(next.toString());
          return null;
        }
        _validateHeaders(page);
        final bytes = await readBoundedBytes(
          page.body,
          maxBytes: ScriptIdentity.maxBytes,
          overflow: badScript,
        );
        if (page.length >= 0 && bytes.length != page.length) throw badScript;
        return bytes;
      }).timeout(remaining);
      if (bytes != null) {
        await decodeScript(bytes);
        return bytes;
      }
      current = redirect ?? (throw badScript);
    }
    throw const SourceFailure('The publisher redirected too many times.');
  } on SourceFailure {
    rethrow;
  } on TimeoutException {
    throw const SourceFailure('The extension download took too long.');
  } on Object {
    throw const SourceFailure(
      'Use a public HTTPS script on the approved publisher site.',
    );
  }
}
