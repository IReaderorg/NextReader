import 'dart:typed_data';

enum ReaderFontOperation {
  pick,
  save,
  register,
  read,
  selection,
  collect,
  cancel,
}

class ReaderFontFailure implements Exception {
  const ReaderFontFailure([
    this.operation = ReaderFontOperation.selection,
    this.cause,
  ]);

  final ReaderFontOperation operation;
  final Object? cause;
}

final class ReaderFont {
  const ReaderFont._(this.digest, this.name, this.size, this.saved);

  // Enough for typical complete CJK faces while bounding each imported file.
  static const maxBytes = 16 * 1024 * 1024;
  static final _digestPattern = RegExp(r'^[0-9a-f]{64}$');
  static final _unsafe = RegExp(
    r'[\x00-\x1f\x7f-\x9f/\\\u2028-\u202e\u2066-\u2069]',
  );

  final String digest;
  final String name;
  final int size;
  final bool saved;

  ReaderFont asSaved() => ReaderFont._(digest, name, size, true);

  String get family => 'NextReader-$digest';
  Map<String, Object> encode() => {
    'digest': digest,
    'name': name,
    'size': size,
    if (saved) 'saved': true,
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
        return ReaderFont._(id, label.trim(), bytes, input['saved'] == true);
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

typedef FontFamilyEntry = ({
  String name,
  String category,
  List<String> variants,
  bool favorite,
});
typedef SavedFace = ({String family, String variant, ReaderFont font});
typedef FontCatalogPage = ({
  List<FontFamilyEntry> families,
  int total,
  List<String> scripts,
  List<SavedFace> downloads,
});

/// Catalog support is optional for preview and file-only repositories.
abstract interface class FontCatalog {
  Future<FontCatalogPage> browse({
    required String search,
    required String category,
    required String script,
    required String order,
    required bool favoritesOnly,
    required int offset,
  });
  Future<Uint8List> preview(String family, String variant, String script);
  Future<ReaderFont> download(String family, String variant);
  Future<void> favorite(String family, bool value);
  Future<void> keep(ReaderFont font);

  /// Clear only this face, even when another session changed the setting.
  Future<void> deselect(ReaderFont font);
  Future<void> forget(ReaderFont font);
}

/// A cancellation request can race a completed save. Only a null result
/// confirms the download stopped before the font was published.
typedef FontDownloadRequest = ({
  Future<ReaderFont?> result,
  Future<void> Function() cancel,
});

abstract interface class CancellableFontCatalog implements FontCatalog {
  FontDownloadRequest downloadRequest(String family, String variant);
}

/// A specimen is a short-lived image. Cancelling it never cancels a
/// separately approved download or removes an installed face.
typedef FontPreviewRequest = ({
  Future<Uint8List?> result,
  Future<void> Function() cancel,
});

abstract interface class CancellableFontPreviews implements FontCatalog {
  FontPreviewRequest previewRequest(
    String family,
    String variant,
    String script,
  );
}
