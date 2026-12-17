import 'dart:convert';

import '../../domain/source.dart';

Map<String, dynamic> portJson(String raw) => _decode<Map<String, dynamic>>(raw);
List<dynamic> portArray(String raw) => _decode<List<dynamic>>(raw);

List<dynamic> firstPortArray(String raw) =>
    _decode<List<dynamic>>(raw, firstArray: true);

bool unavailableRow(Map<String, dynamic> row) =>
    const ['paid', 'locked', 'isPaid', 'isLocked', 'is_premium', 'mature'].any((
      key,
    ) {
      final marker = row[key];
      return marker != null &&
          !const [
            'false',
            '0',
            '',
          ].contains(marker.toString().trim().toLowerCase());
    }) ||
    row['paidModel'] != null && row['paidModel'].toString().trim().isNotEmpty;

/// The HTTP client bounds streamed bytes. Also bound nesting and collection
/// sizes before jsonDecode allocates a tree for an untrusted response.
T _decode<T>(String raw, {bool firstArray = false}) {
  const invalid = SourceFailure('Invalid or oversized source response.');
  if (raw.length > 2 * 1024 * 1024 || firstArray && !raw.startsWith('[')) {
    throw invalid;
  }
  var depth = 0, values = 0, quoted = false;
  for (var i = 0; i < raw.length; i++) {
    final code = raw.codeUnitAt(i);
    if (quoted && code == 92) {
      i++;
      continue;
    }
    if (code == 34) {
      quoted = !quoted;
      continue;
    }
    if (quoted) continue;
    if (code == 91 || code == 123) {
      depth++;
      values++;
    } else if (code == 93 || code == 125) {
      depth--;
    } else if (code == 44) {
      values++;
    }
    if (depth < 0 || depth > 24 || values > 20000) throw invalid;
    if (firstArray && code == 93 && depth == 0) {
      raw = raw.substring(0, i + 1);
      break;
    }
  }
  try {
    final Object? decoded = jsonDecode(raw);
    if (decoded is T) return decoded;
  } on FormatException {
    throw invalid;
  }
  throw invalid;
}
