import 'dart:convert';

/// Encodes native media telemetry / track lists for the video controls bridge.
String encodeNativeJson(Object? value) => jsonEncode(value);

/// Decodes a JSON command sent by `VideoControls` into a command map.
Map<String, dynamic>? decodeNativeCommand(String raw) {
  final decoded = jsonDecode(raw);
  return decoded is Map<String, dynamic> ? decoded : null;
}
