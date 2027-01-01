import 'dart:convert';

import 'package:http/http.dart' as http;

/// Platform HTTP helper for lightweight public subtitle lookups & downloads.
Future<String?> fetchPublicText(
  Uri uri, {
  Map<String, String>? headers,
  Duration timeout = const Duration(seconds: 10),
  int maxBytes = 2 * 1024 * 1024,
}) async {
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  final response = await http.get(uri, headers: headers).timeout(timeout);
  if (response.statusCode != 200 || response.bodyBytes.length > maxBytes) {
    return null;
  }
  return utf8.decode(response.bodyBytes, allowMalformed: true);
}
