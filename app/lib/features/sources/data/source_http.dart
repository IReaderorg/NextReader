import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../shared/data/bounded_bytes.dart';
import '../domain/source.dart';
import 'reviewed_ports.dart';
import 'ports/madara.dart';
import 'ports/kays_translations.dart';
import 'ports/wuxia_site_co.dart';
import 'ports/novels_online.dart';
import 'ports/turkish_archive.dart';
import 'ports/chinese.dart';
import 'ports/public.dart';
import 'ports/site.dart';
import 'ports/readwn.dart';

typedef _Form = ({
  Map<String, String> fields,
  Map<String, String> headers,
  bool allowSearchRedirect,
});

/// One client per request permits closing timed-out and cancelled streams.
class SourceHttp {
  SourceHttp({this.createClient = http.Client.new});
  final http.Client Function() createClient;

  Future<String> get(Uri uri, {int limit = 2 * 1024 * 1024, Source? source}) =>
      _request(uri, source, limit, _text);

  Future<Uint8List> getImage(Uri uri, {required Source source}) =>
      _request(uri, source, 4 * 1024 * 1024, _cover);

  static String _text(Uint8List data, String? type) => utf8.decode(data);

  static Uint8List _cover(Uint8List data, String? type) {
    final magic = switch (type?.split(';').first.trim().toLowerCase()) {
      'image/jpeg' => const [255, 216, 255],
      'image/png' => const [137, 80, 78, 71, 13, 10, 26, 10],
      _ => const <int>[],
    };
    if (magic.isEmpty ||
        data.length < magic.length ||
        magic.indexed.any((e) => data[e.$1] != e.$2)) {
      throw const SourceFailure('Use a JPEG or PNG cover.');
    }
    return data;
  }

  /// Only a reviewed listing may choose a field, page and endpoint.
  Future<String> postListing(
    Source source,
    CatalogRules listing,
    int page,
  ) async {
    final fields = switch (source) {
      WuxiaSiteCo() => source.form(listing, page),
      KaysTranslations() => source.form(listing, page),
      _ => throw const SourceFailure('Unsupported listing form.'),
    };
    return _request(
      source.base.resolve(listing.url),
      source,
      2 * 1024 * 1024,
      _text,
      form: (fields: fields, headers: const {}, allowSearchRedirect: false),
    );
  }

  /// Only a reviewed source can construct a public form. It cannot
  /// supply a destination, custom headers, cookies or redirect policy.
  Future<String> postArchive(TurkishSource source, ArchiveForm request) async {
    final fields = source.fields(request);
    return _request(
      source.base.resolve('/wp-admin/admin-ajax.php'),
      source,
      2 * 1024 * 1024,
      _text,
      form: (fields: fields, headers: const {}, allowSearchRedirect: false),
    );
  }

  /// A reviewed site may submit one title. Only its read-only result can redirect.
  Future<String> postSearch(Source source, String query) async {
    if (query.trim().isEmpty ||
        query.length > 512 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(query)) {
      throw const SourceFailure('Invalid title search.');
    }
    final fields = switch (source) {
      NovelsOnline() => {'keyword': query.trim(), 'search': '1'},
      Shu69Source() => {'searchkey': query},
      KaysTranslations() => {'action': 'kay_series_search', 'q': query.trim()},
      _ => null,
    };
    if (fields != null) {
      return _request(
        source.base.resolve(source.search!.url),
        source,
        2 * 1024 * 1024,
        _text,
        form: (fields: fields, headers: const {}, allowSearchRedirect: false),
      );
    }
    if (source is! ReadWnSource) {
      throw const SourceFailure('Unsupported search form.');
    }
    return _request(
      source.base.resolve(source.search!.url),
      source,
      2 * 1024 * 1024,
      _text,
      form: (
        fields: {
          'show': 'title',
          'tempid': '1',
          'tbname': 'news',
          'keyboard': query,
        },
        headers: source.searchHeaders,
        allowSearchRedirect: true,
      ),
    );
  }

  /// Read-only endpoints and fields are pinned to each reviewed edition.
  Future<String> postChapters(
    Source source,
    String bookId, {
    required bool alternate,
  }) async {
    if (source is PublicSource && !alternate) {
      final request = source.chapterRequest(bookId);
      return _request(
        request.url,
        source,
        2 * 1024 * 1024,
        _text,
        form: (
          fields: request.fields,
          headers: const {},
          allowSearchRedirect: false,
        ),
      );
    }
    if (source is MadaraSource && source.pathForm) {
      return _request(
        source.formEndpoint(bookId, alternate: alternate),
        source,
        2 * 1024 * 1024,
        _text,
        form: (fields: const {}, headers: const {}, allowSearchRedirect: false),
      );
    }
    if (source is! MadaraSource || source.pathForm || !validBookId(bookId)) {
      throw const SourceFailure('Invalid chapter form.');
    }
    final path = alternate ? '/ajax/chapters/' : '/wp-admin/admin-ajax.php';
    return _request(
      source.base.resolve(path),
      source,
      2 * 1024 * 1024,
      _text,
      form: (
        fields: {'action': 'manga_get_chapters', 'manga': bookId},
        headers: const {},
        allowSearchRedirect: false,
      ),
    );
  }

  Future<T> _request<T>(
    Uri uri,
    Source? source,
    int limit,
    T Function(Uint8List, String?) decode, {
    _Form? form,
  }) async {
    final client = createClient();
    try {
      final (data, type) = await _send(
        client,
        sourceUrl(uri.toString(), origin: source?.base),
        limit,
        const bool.fromEnvironment('dart.library.io')
            ? requestHeaders(source)
            : const {},
        form,
      ).timeout(const Duration(seconds: 18));
      return decode(data, type);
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

  Future<(Uint8List, String?)> _send(
    http.Client client,
    Uri initial,
    int limit,
    Map<String, String> headers,
    _Form? form,
  ) async {
    var current = initial;
    for (var i = 0; i < 4; i++) {
      final request = http.Request(form == null ? 'GET' : 'POST', current)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (form != null) {
        request.bodyFields = form.fields;
        if (const bool.fromEnvironment('dart.library.io')) {
          request.headers.addAll(form.headers);
        }
      }
      final response = await client.send(request);
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        await response.stream.listen(null).cancel();
        if (form != null) {
          if (!form.allowSearchRedirect ||
              !const {302, 303}.contains(response.statusCode)) {
            throw const SourceFailure('The source form redirected.');
          }
          form = null;
        }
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
      return (
        await readBounded(response.stream, limit),
        response.headers['content-type'],
      );
    }
    throw const SourceFailure('Too many redirects.');
  }
}

Future<Uint8List> readBounded(Stream<List<int>> stream, int limit) =>
    readBoundedBytes(
      stream,
      maxBytes: limit,
      overflow: const SourceFailure('File exceeds the size limit.'),
    );
