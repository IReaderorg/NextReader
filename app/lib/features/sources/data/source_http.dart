import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../domain/source.dart';
import 'reviewed_ports.dart';

/// One client per request permits closing timed-out and cancelled streams.
class SourceHttp {
  SourceHttp({this.createClient = http.Client.new});
  final http.Client Function() createClient;

  Future<String> get(
    Uri uri, {
    int limit = 2 * 1024 * 1024,
    Source? source,
  }) async {
    final client = createClient();
    try {
      return await _get(
        client,
        sourceUrl(uri.toString(), origin: source?.base),
        limit,
        const bool.fromEnvironment('dart.library.io')
            ? requestHeaders(source)
            : const {},
      ).timeout(const Duration(seconds: 18));
    } on TimeoutException {
      throw const SourceFailure('The source took too long to respond.');
    } on FormatException {
      throw const SourceFailure('Use a public HTTPS address and UTF-8 text.');
    } on http.ClientException {
      throw const SourceFailure(
        'Couldn’t connect. Check the connection or try another source.',
      );
    } finally {
      client.close();
    }
  }

  Future<String> _get(
    http.Client client,
    Uri initial,
    int limit,
    Map<String, String> headers,
  ) async {
    var current = initial;
    for (var i = 0; i < 4; i++) {
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await client.send(request);
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        await response.stream.listen(null).cancel();
        current = sourceUrl(
          response.headers['location'] ?? '',
          base: current,
          origin: initial,
        );
        continue;
      }
      if (response.statusCode != 200) {
        throw SourceFailure('Source returned HTTP ${response.statusCode}.');
      }
      if ((response.contentLength ?? 0) > limit) {
        throw const SourceFailure('Response exceeds the size limit.');
      }
      return utf8.decode(await readBounded(response.stream, limit));
    }
    throw const SourceFailure('Too many redirects.');
  }
}

Future<Uint8List> readBounded(Stream<List<int>> stream, int limit) async {
  final data = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (data.length + chunk.length > limit) {
      throw const SourceFailure('File exceeds the size limit.');
    }
    data.add(chunk);
  }
  return data.takeBytes();
}
