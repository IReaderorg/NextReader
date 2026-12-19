import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;

import '../../../shared/data/bounded_bytes.dart';
import '../domain/tracking.dart';

typedef Json = Map<String, Object?>;

/// Only provider-owned endpoints may receive credentials. Requests never
/// follow redirects, echo provider errors or include credentials in the URL.
final class TrackerHttp {
  const TrackerHttp({
    this.createClient = http.Client.new,
    this.timeout = const Duration(seconds: 15),
  });
  final http.Client Function() createClient;
  final Duration timeout;
  static const _limit = 512 * 1024;
  static final _hosts = {
    for (final tracker in Tracker.values) ?tracker.apiHost,
    'anilist.co',
    'myanimelist.net',
  };

  Future<Json> request(
    String method,
    Uri url, {
    String? token,
    Object? json,
    Map<String, String>? form,
    bool jsonApi = false,
    bool allowMissing = false,
    Uri? trustedOrigin,
  }) async {
    final allowed = trustedOrigin == null
        ? _hosts.contains(url.host)
        : trustedOrigin.scheme == 'https' && trustedOrigin.host == url.host;
    if (url.scheme != 'https' ||
        !allowed ||
        url.port != 443 ||
        url.userInfo.isNotEmpty ||
        url.hasFragment) {
      throw TrackIssue.rejected;
    }
    if (token != null && !validToken(token)) throw TrackIssue.credentials;
    final client = createClient();
    final abort = Completer<void>();
    try {
      final mime = jsonApi ? 'application/vnd.api+json' : 'application/json';
      final request =
          http.AbortableRequest(method, url, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers['Accept'] = mime;
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      if (form != null) {
        request.bodyFields = form;
      } else if (json != null) {
        request.headers['Content-Type'] = mime;
        request.bodyBytes = utf8.encode(jsonEncode(json));
      }
      return await _send(client, request, allowMissing).timeout(timeout);
    } on TimeoutException {
      abort.complete();
      throw TrackIssue.unavailable;
    } on TrackIssue {
      rethrow;
    } on FormatException {
      throw TrackIssue.invalidResponse;
    } on Exception {
      throw TrackIssue.unavailable;
    } finally {
      client.close();
    }
  }

  Future<Json> _send(
    http.Client client,
    http.BaseRequest request,
    bool allowMissing,
  ) async {
    final response = await client.send(request);
    final status = response.statusCode;
    if (status < 200 ||
        status > 299 ||
        (response.contentLength ?? 0) > _limit) {
      await response.stream.listen(null).cancel();
      if (status == 404 && allowMissing) return {};
      throw switch (status) {
        401 || 403 => TrackIssue.credentials,
        429 => TrackIssue.busy,
        400 || 409 || 422 => TrackIssue.rejected,
        >= 200 && < 300 => TrackIssue.invalidResponse,
        _ => TrackIssue.unavailable,
      };
    }
    final bytes = await readBoundedBytes(
      response.stream,
      maxBytes: _limit,
      overflow: TrackIssue.invalidResponse,
    );
    if (bytes.length > 32 * 1024) return compute(_decode, bytes);
    return _decode(bytes);
  }
}

Json _decode(List<int> bytes) {
  if (bytes.isEmpty) return {};
  final data = jsonDecode(utf8.decode(bytes));
  if (data is List) return {'items': data};
  if (data is! Json) throw const FormatException();
  return data;
}
