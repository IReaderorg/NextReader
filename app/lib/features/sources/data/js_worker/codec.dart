import 'dart:convert';
import 'dart:typed_data';

import '../../domain/source.dart';
import 'contract.dart';

Never invalid() => throw const JsWorkerException('invalid');

bool withinBytes(String value, int max) =>
    value.length <= max && utf8.encode(value).length <= max;

Uri publicEndpoint(String raw, {bool grant = false}) {
  if (raw.length > 4096 ||
      !raw.startsWith('https://') ||
      RegExp(r'[\s\\#\x00-\x1f\x7f]').hasMatch(raw)) {
    invalid();
  }
  final uri = sourceUrl(raw);
  final authority = raw.substring(8).split(RegExp(r'[/?]')).first;
  if (authority != uri.host ||
      uri.host.length > 253 ||
      uri.host
          .split('.')
          .any((label) => label.length > 63 || label.endsWith('-')) ||
      uri.host.endsWith('.onion') ||
      uri.host.endsWith('.home.arpa') ||
      grant && uri.origin != raw) {
    invalid();
  }
  return uri;
}

bool _key(Object? key) =>
    key is String &&
    withinBytes(key, 4096) &&
    key.trim().isNotEmpty &&
    !key.contains('\x00');

Uint8List encodeRequest(JsRequest request) {
  final op = request.operation;
  if (!withinBytes(request.id, 180) ||
      request.id.trim().isEmpty ||
      request.id.contains('\x00') ||
      request.approvedOrigins.length > 32 ||
      !withinBytes(request.script, maxScriptBytes) ||
      request.script.isEmpty ||
      request.script.contains('\x00') ||
      op.page < 1 ||
      op.page > 0xffffffff ||
      !withinBytes(op.value, 4096) ||
      (op.kind == JsKind.novel || op.kind == JsKind.chapter) &&
          !_key(op.value)) {
    invalid();
  }
  for (final grant in request.approvedOrigins) {
    publicEndpoint(grant, grant: true);
  }
  final bytes = utf8.encode(
    jsonEncode({
      'v': 1,
      'type': 'run',
      'id': request.id,
      'script': request.script,
      'origins': request.approvedOrigins.toList(),
      'operation': {
        'kind': op.kind.name,
        if (op.kind == JsKind.search) 'term': op.value,
        if (op.kind == JsKind.search || op.kind == JsKind.popular)
          'page': op.page,
        if (op.kind == JsKind.popular) 'latest': op.latest,
        if (op.kind == JsKind.novel || op.kind == JsKind.chapter)
          'path': op.value,
      },
    }),
  );
  if (bytes.length > maxFrameBytes) invalid();
  return bytes;
}

Map<String, Object?> decodeFrame(Uint8List data) {
  if (data.isEmpty || data.length > maxFrameBytes) invalid();
  final value = jsonDecode(utf8.decode(data));
  if (value is! Map<String, Object?> || value['v'] is! int || value['v'] != 1) {
    invalid();
  }
  return value;
}

Map<String, Object?> decodeTerminal((JsKind, Uint8List) input) {
  final (kind, bytes) = input;
  final data = decodeFrame(bytes);
  if (data.length != 3) invalid();
  if (data['type'] == 'error') {
    final reason = data['error'];
    if (reason is String && withinBytes(reason, 80)) return data;
    if (reason is! Map<String, Object?> || reason.length != 1) invalid();
    if (reason['OriginRequired'] case final String origin) {
      publicEndpoint(origin, grant: true);
    } else if (reason['Broker'] is! String) {
      invalid();
    }
    return data;
  }
  final output = data['output'];
  if (data['type'] != 'result' ||
      output is! Map<String, Object?> ||
      output.length != 1) {
    invalid();
  }
  bool entry(Object? item) =>
      item is Map<String, Object?> && _key(item['name']) && _key(item['path']);
  switch (kind) {
    case JsKind.popular:
    case JsKind.search:
      final books = output['Books'];
      if (books is! List<Object?> ||
          books.length > 500 ||
          !books.every(entry)) {
        invalid();
      }
    case JsKind.novel:
      final novel = output['Novel'];
      if (novel is! Map<String, Object?> || !entry(novel)) invalid();
      final chapters = novel['chapters'];
      if (chapters is! List<Object?> ||
          chapters.length > 10000 ||
          !chapters.every(entry)) {
        invalid();
      }
    case JsKind.chapter:
      final html = output['Chapter'];
      if (html is! String ||
          html.trim().isEmpty ||
          !withinBytes(html, maxBodyBytes)) {
        invalid();
      }
  }
  return data;
}
