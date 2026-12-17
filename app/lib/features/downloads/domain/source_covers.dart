import 'dart:typed_data';

import '../../sources/domain/source.dart';

/// Keep a small list of candidate URLs. Browsing a page never fetches its
/// images. A caller may request artwork only for a book it actually saves.
final class SourceCovers {
  SourceCovers(this._load);
  final Future<Uint8List> Function(Source, Uri) _load;
  final _candidates = <(String, Uri), ({Source source, Uri image})>{};
  int _loading = 0;

  void remember(Source source, Uri book, Uri image) {
    try {
      final key = (source.id, sourceUrl(book.toString(), origin: source.base));
      final safe = sourceUrl(image.toString(), origin: source.base);
      _candidates.remove(key);
      if (_candidates.length >= 256) _candidates.remove(_candidates.keys.first);
      _candidates[key] = (source: source, image: safe);
    } on FormatException {
      return;
    }
  }

  Uri? take(Source source, Uri book) {
    final value = _candidates.remove((source.id, book));
    return identical(value?.source, source) ? value?.image : null;
  }

  Future<Uint8List?> fetch(Source source, Uri image) async {
    if (_loading >= 2) return null;
    _loading++;
    try {
      final uri = sourceUrl(image.toString(), origin: source.base);
      final bytes = await _load(source, uri);
      if (bytes.isEmpty || bytes.length > 4 * 1024 * 1024) return null;
      return bytes;
    } finally {
      _loading--;
    }
  }
}
