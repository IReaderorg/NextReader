import 'dart:convert';

final _loopbackTicket = RegExp(
  r'^http://127\.0\.0\.1:[1-9]\d{0,4}/[0-9a-f]{64}$',
);

/// Appends the Rust loopback media server's required path suffix (`/video`,
/// `/video.m3u8`, or `/video.mpd`) to local playback tickets. Direct URLs or
/// already-suffixed addresses are returned unchanged.
String resolveNativeMediaUrl(String address, {String? format}) {
  if (!_loopbackTicket.hasMatch(address)) return address;
  final suffix = switch (format?.trim().toLowerCase()) {
    'hls' => '.m3u8',
    'dash' => '.mpd',
    _ => '',
  };
  return '$address/video$suffix';
}

/// Returns `true` when a libmpv error log indicates a fatal open/network
/// failure rather than a recoverable hardware-decoder probe warning.
bool isFatalNativeMediaError(String error) {
  final lower = error.toLowerCase();
  if (lower.contains('hwdec') ||
      lower.contains('hardware decoder') ||
      lower.contains('mediacodec') ||
      lower.contains('d3d11') ||
      lower.contains('vaapi') ||
      lower.contains('videotoolbox')) {
    return false;
  }
  return lower.contains('failed to open') ||
      lower.contains('failed to recognize file format') ||
      lower.contains('cannot open') ||
      lower.contains('no such file') ||
      lower.contains('no video or audio streams') ||
      lower.contains('http error') ||
      lower.contains('tcp:') ||
      lower.contains('404 not found') ||
      lower.contains('403 forbidden') ||
      lower.contains('410 gone') ||
      lower.contains('502 bad gateway') ||
      lower.contains('503 service unavailable') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('timed out');
}

/// Encodes native media telemetry / track lists for the video controls bridge.
String encodeNativeJson(Object? value) => jsonEncode(value);

/// Decodes a JSON command sent by `VideoControls` into a command map.
Map<String, dynamic>? decodeNativeCommand(String raw) {
  final decoded = jsonDecode(raw);
  return decoded is Map<String, dynamic> ? decoded : null;
}
