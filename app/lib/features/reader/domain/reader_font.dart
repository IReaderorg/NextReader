enum ReaderFontOperation { pick, save, register, read, selection, collect }

class ReaderFontFailure implements Exception {
  const ReaderFontFailure([
    this.operation = ReaderFontOperation.selection,
    this.cause,
  ]);

  final ReaderFontOperation operation;
  final Object? cause;
}

final class ReaderFont {
  const ReaderFont._(this.digest, this.name, this.size);

  // Enough for typical complete CJK faces while bounding each imported file.
  static const maxBytes = 16 * 1024 * 1024;
  static final _digestPattern = RegExp(r'^[0-9a-f]{64}$');
  static final _unsafe = RegExp(
    r'[\x00-\x1f\x7f-\x9f/\\\u2028-\u202e\u2066-\u2069]',
  );

  final String digest;
  final String name;
  final int size;

  String get family => 'NextReader-$digest';
  Map<String, Object> encode() => {
    'digest': digest,
    'name': name,
    'size': size,
  };

  static ReaderFont? restore(Object? input) {
    if (input case {
      'digest': final String id,
      'name': final String label,
      'size': final int bytes,
    }) {
      if (_digestPattern.hasMatch(id) &&
          label.trim().isNotEmpty &&
          label.length <= 96 &&
          !_unsafe.hasMatch(label) &&
          bytes > 0 &&
          bytes <= maxBytes) {
        return ReaderFont._(id, label.trim(), bytes);
      }
    }
    return null;
  }
}

abstract interface class ReaderFontRepository {
  Future<ReaderFont?> importFont();
  Future<void> activate(ReaderFont font, {bool Function()? current});
  Future<void> collect(ReaderFont? selected);
}
