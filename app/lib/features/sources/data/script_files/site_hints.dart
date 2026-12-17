import 'dart:convert';
import 'dart:typed_data';

import '../../domain/source.dart';

/// Publisher data is untrusted. A hint can only populate a review field
/// after a deliberate tap. It never grants access or initiates a request.
String? websiteHint(Object? value) {
  if (value is! String || value.length > 1024) return null;
  try {
    final url = scriptEndpoint(value);
    if (url.hasQuery ||
        url.host.startsWith('xn--') ||
        url.host.contains('.xn--')) {
      return null;
    }
    return url.origin;
  } on FormatException {
    return null;
  }
}

final _literal = RegExp(
  r'''(?:^|[^\w$])(?:site|baseUrl|baseURL|BASE_URL|["'](?:site|baseUrl|baseURL)["'])\s{0,32}[:=]\s{0,32}(['"])(https://[^'"\\\s]{1,1016})\1(?=\s{0,32}(?:[,;}\)]|$))''',
  multiLine: true,
);

/// Read a limited number of literal assignments, never evaluate JS.
List<String> scriptSites(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > ScriptIdentity.maxBytes) return const [];
  final code = utf8.decode(bytes, allowMalformed: true);
  final values = <String>{};
  for (final match in _literal.allMatches(code).take(32)) {
    if (websiteHint(match[2]) case final hint?) values.add(hint);
    if (values.length == 4) break;
  }
  return values.toList(growable: false);
}
