import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../../../shared/data/bounded_bytes.dart';
import '../../domain/source.dart';
import '../js_worker/codec.dart' show publicEndpoint;
import '../js_worker/network.dart' show readPinnedDocument;
import '../source_image.dart';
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

void _validateHeaders(ScriptPage page, int limit, bool image) {
  if (page.status != 200) {
    throw SourceFailure('The publisher returned HTTP ${page.status}.');
  }
  if (page.type == null ||
      page.length > limit ||
      (page.encoding != null && page.encoding!.toLowerCase() != 'identity')) {
    throw badScript;
  }
  if (image) return;
  final type = ContentType.parse(page.type!);
  final charset = type.charset?.toLowerCase();
  if (!_types.contains(type.mimeType.toLowerCase()) ||
      charset != null && charset != 'utf-8' && charset != 'utf8') {
    throw badScript;
  }
}

Future<Uint8List> downloadScript(Uri requested, VisitScriptPage visit) =>
    _download(requested, visit);

Future<Uint8List> downloadScriptCover(
  Source source,
  Uri image, {
  VisitScriptPage visit = visitScriptPage,
}) => _download(image, visit, artwork: source);

/// Both publisher downloads and optional script artwork receive a fresh TLS
/// connection with a pinned peer and a single deadline across same-site hops.
Future<Uint8List> _download(
  Uri requested,
  VisitScriptPage visit, {
  Source? artwork,
}) async {
  final clock = Stopwatch()..start();
  final total = Duration(seconds: artwork == null ? 18 : 5);
  final limit = artwork == null ? ScriptIdentity.maxBytes : maxCoverBytes;
  final seen = <Uri>{};
  try {
    Uri endpoint(Uri uri) => artwork == null
        ? publicEndpoint(uri.toString())
        : sourceCover(artwork, uri.toString());
    final original = endpoint(requested);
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
          redirect = endpoint(next);
          return null;
        }
        _validateHeaders(page, limit, artwork != null);
        final bytes = await readBoundedBytes(
          page.body,
          maxBytes: limit,
          overflow: badScript,
        );
        if (page.length >= 0 && bytes.length != page.length) throw badScript;
        return artwork == null ? bytes : checkCover(bytes, page.type);
      }).timeout(remaining);
      if (bytes != null) {
        if (artwork == null) await decodeScript(bytes);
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
