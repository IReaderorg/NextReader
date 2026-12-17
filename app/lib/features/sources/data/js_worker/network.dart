import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../../shared/data/bounded_bytes.dart';
import 'codec.dart' show publicEndpoint;
import 'contract.dart';

/// Mixed public/private answers are denied as a unit. No fallback DNS lookup.
InternetAddress? selectPeer(List<InternetAddress> addresses) {
  if (addresses.isEmpty || addresses.length > 64 || !addresses.every(_public)) {
    return null;
  }
  return addresses.first;
}

bool _public(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    final a = b[0], second = b[1], third = b[2];
    if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
    if (a == 100 && second >= 64 && second <= 127) return false;
    if (a == 169 && second == 254) return false;
    if (a == 172 && second >= 16 && second <= 31) return false;
    if (a == 192 &&
        (second == 168 ||
            second == 0 && (third == 0 || third == 2) ||
            second == 31 && third == 196 ||
            second == 52 && third == 193 ||
            second == 88 && third == 99 ||
            second == 175 && third == 48)) {
      return false;
    }
    if (a == 198 &&
        (second == 18 || second == 19 || second == 51 && third == 100)) {
      return false;
    }
    if (a == 203 && second == 0 && third == 113) return false;
    return true;
  }
  // IPv6 global unicast only, excluding protocol assignments, documentation,
  // 6to4 and AS112. Mapped IPv4, local addresses and NAT64 are outside 2000::/3.
  if (address.type != InternetAddressType.IPv6 || (b[0] & 0xe0) != 0x20) {
    return false;
  }
  if (b[0] == 0x20 && b[1] == 1 && (b[2] < 2 || b[2] == 0x0d && b[3] == 0xb8)) {
    return false;
  }
  if (b[0] == 0x20 && b[1] == 2) return false;
  if (b[0] == 0x3f && b[1] == 0xff && (b[2] & 0xf0) == 0) return false;
  if (b[0] == 0x26 &&
      b[1] == 0x20 &&
      b[2] == 0 &&
      b[3] == 0x4f &&
      b[4] == 0x80 &&
      b[5] == 0) {
    return false;
  }
  return true;
}

Future<JsReply?> fetch(JsFetch request, JsCancellation cancel) async {
  cancel.check();
  final operation = _PinnedConnection(request.url, request.remaining);
  final unsubscribe = cancel.onCancel(operation.close);
  try {
    return await operation.send(request).timeout(request.remaining);
  } on IOException {
    return null;
  } on FormatException {
    return null;
  } on JsWorkerException {
    return null;
  } finally {
    unsubscribe();
    operation.close();
  }
}

/// Trusted downloaders may inspect one direct HTTPS GET. No automatic redirect
/// or cookie handling. The reader must finish consuming the response in scope.
Future<T> readPinnedDocument<T>(
  Uri uri,
  Duration timeout,
  Future<T> Function(HttpClientResponse response) read,
) async {
  final operation = _PinnedConnection(publicEndpoint(uri.toString()), timeout);
  try {
    return await operation.open().then(read).timeout(timeout);
  } finally {
    operation.close();
  }
}

/// Fresh state per fetch. Do not inherit proxy settings, cookies, client keys,
/// credentials or a previous connection's DNS and TLS decisions.
final class _PinnedConnection {
  _PinnedConnection(this.url, this.timeout);
  final Uri url;
  final Duration timeout;
  final _tls = SecurityContext(withTrustedRoots: true);
  late final _client = HttpClient(context: _tls)
    ..connectionTimeout = timeout
    ..autoUncompress = false
    ..connectionFactory = _connect
    ..findProxy = (_) => 'DIRECT';
  ConnectionTask<Socket>? _pending;
  Socket? _socket;
  bool _closed = false;

  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxy,
    int? port,
  ) async {
    if (proxy != null ||
        port != null ||
        uri.origin != url.origin ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty) {
      throw const JsWorkerException('invalid');
    }
    return ConnectionTask.fromSocket(_secureSocket(uri), _abortSocket);
  }

  Future<Socket> _secureSocket(Uri uri) async {
    final peer = selectPeer(await InternetAddress.lookup(uri.host));
    if (peer == null || _closed) throw const JsWorkerException('denied');
    final pending = await Socket.startConnect(peer, 443);
    _pending = pending;
    if (_closed) pending.cancel();
    final raw = await pending.socket;
    _pending = null;
    _socket = raw;
    if (_closed ||
        raw.remotePort != 443 ||
        !listEquals(raw.remoteAddress.rawAddress, peer.rawAddress)) {
      raw.destroy();
      throw const JsWorkerException('denied');
    }
    // A custom connectionFactory owns the TLS handshake. Preserve SNI and
    // validate certificates against the approved host after connecting by IP.
    final socket = await SecureSocket.secure(
      raw,
      host: uri.host,
      context: _tls,
    );
    if (_closed) {
      socket.destroy();
      throw const JsWorkerException('cancelled');
    }
    _socket = socket;
    return socket;
  }

  Future<HttpClientResponse> open({
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final outgoing = await _client.openUrl(method, url);
    outgoing.followRedirects = false;
    outgoing.persistentConnection = false;
    headers.forEach(outgoing.headers.set);
    // Avoid expanding an unbounded compressed body inside the app process.
    outgoing.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (body case final String text) {
      final bytes = utf8.encode(text);
      outgoing.contentLength = bytes.length;
      outgoing.add(bytes);
    }
    return outgoing.close();
  }

  Future<JsReply> send(JsFetch request) async {
    final response = await open(
      method: request.method,
      headers: request.headers,
      body: request.body,
    );
    final status = response.statusCode;
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    if (status < 200 ||
        status >= 600 ||
        status >= 300 && status < 400 ||
        response.contentLength > request.maxBytes ||
        encoding != null && encoding.toLowerCase() != 'identity') {
      throw const JsWorkerException('denied');
    }
    final headers = <String, String>{};
    for (final name in const [
      'content-type',
      'content-language',
      'retry-after',
    ]) {
      final values = response.headers[name];
      if (values != null) headers[name] = values.join(', ');
    }
    final bytes = await readBoundedBytes(
      response,
      maxBytes: request.maxBytes,
      overflow: const JsWorkerException('tooLarge'),
    );
    return JsReply(status: status, headers: headers, body: utf8.decode(bytes));
  }

  void _abortSocket() {
    _pending?.cancel();
    _socket?.destroy();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _abortSocket();
    _client.close(force: true);
  }
}
