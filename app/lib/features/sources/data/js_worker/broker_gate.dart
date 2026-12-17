import 'dart:async';
import 'dart:convert';

import 'codec.dart';
import 'contract.dart';

const _requestHeaders = {
  'accept',
  'accept-language',
  'content-type',
  'x-requested-with',
};
const _responseHeaders = {'content-type', 'content-language', 'retry-after'};

Map<String, String> _headers(Object? raw, Set<String> allowed) {
  if (raw is! Map<Object?, Object?> || raw.length > allowed.length) invalid();
  final result = <String, String>{};
  var remaining = 16 << 10;
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String ||
        value is! String ||
        !allowed.contains(key) ||
        value.length > remaining ||
        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(value)) {
      invalid();
    }
    remaining -= key.length + utf8.encode(value).length;
    if (remaining < 0) invalid();
    result[key] = value;
  }
  return Map.unmodifiable(result);
}

/// The app checks each event independently of either native host.
final class BrokerGate {
  BrokerGate(this._origins, this._broker, this._cancel);

  final Set<String> _origins;
  final JsBroker _broker;
  final JsCancellation _cancel;
  int _serial = 0;
  int _remaining = 8 << 20;
  bool _pending = false;

  Future<Map<String, Object?>?> fetch(Map<Object?, Object?> event) async {
    _cancel.check();
    try {
      final request = _parse(event);
      _pending = true;
      final reply = await Future.any<JsReply?>([
        _broker(request, _cancel),
        _cancel.interrupted,
      ]).timeout(request.remaining);
      _cancel.check();
      if (reply == null) return null;
      if (reply.status < 200 ||
          reply.status >= 600 ||
          reply.status >= 300 && reply.status < 400 ||
          !withinBytes(reply.body, request.maxBytes)) {
        invalid();
      }
      _remaining -= utf8.encode(reply.body).length;
      return {
        'status': reply.status,
        'headers': _headers(reply.headers, _responseHeaders),
        'body': reply.body,
      };
    } on TimeoutException {
      unawaited(_cancel.stop('timeout'));
      throw const JsWorkerException('timeout');
    } on FormatException {
      unawaited(_cancel.stop('invalid'));
      invalid();
    } on JsWorkerException catch (e) {
      unawaited(_cancel.stop(e.code));
      rethrow;
    } finally {
      _pending = false;
    }
  }

  JsFetch _parse(Map<Object?, Object?> event) {
    final serial = event['serial'];
    final url = event['url'];
    final method = event['method'];
    final body = event['body'];
    final ms = event['remainingMs'];
    final bytes = event['maxBytes'];
    if (_pending ||
        serial is! int ||
        serial != _serial + 1 ||
        serial > 12 ||
        url is! String ||
        method is! String ||
        !(method == 'POST' || method == 'GET' && body == null) ||
        (body != null && (body is! String || !withinBytes(body, 64 << 10))) ||
        ms is! int ||
        ms < 1 ||
        ms > 12000 ||
        bytes is! int ||
        bytes < 1 ||
        bytes > maxBodyBytes ||
        bytes > _remaining) {
      invalid();
    }
    final endpoint = publicEndpoint(url);
    if (!_origins.contains(endpoint.origin)) invalid();
    _serial = serial;
    return JsFetch(
      serial: serial,
      url: endpoint,
      method: method,
      headers: _headers(event['headers'], _requestHeaders),
      body: body as String?,
      remaining: Duration(milliseconds: ms),
      maxBytes: bytes,
    );
  }
}
