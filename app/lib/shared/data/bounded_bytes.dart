import 'dart:typed_data';

/// Limit actual streamed bytes even when Content-Length is missing or inaccurate.
/// The caller owns the error type and the user-facing recovery action.
Future<Uint8List> readBoundedBytes(
  Stream<List<int>> stream, {
  required int maxBytes,
  required Exception overflow,
}) async {
  if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
  final data = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (chunk.length > maxBytes - data.length) throw overflow;
    data.add(chunk);
  }
  return data.takeBytes();
}
