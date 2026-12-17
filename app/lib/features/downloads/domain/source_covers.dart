import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';

abstract interface class CoverRenderer {
  Future<Uint8List> thumbnail(Uint8List bytes);
}

typedef _Key = (InstalledSource, Uri);

/// Retain only candidate locations and bounded, re-encoded thumbnails in
/// memory. Full source images go to the library only on an explicit save.
final class SourceCovers {
  SourceCovers(this._load);
  final Future<Uint8List> Function(Source, Uri) _load;
  final _candidates = <(String, Uri), ({Source source, Uri image})>{};
  final _preview = <_Key, Uint8List>{};
  final _jobs = <_Key, Future<Uint8List?>>{};
  final _waiting = Queue<void Function()>();
  int _bytes = 0;
  int _loading = 0;

  void remember(Source source, Uri book, Uri image) {
    if (source.script != null) return;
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

  Uri? imageFor(Source source, Uri book) {
    final value = _candidates[(source.id, book)];
    return identical(value?.source, source) ? value?.image : null;
  }

  Future<Uint8List?> preview(
    InstalledSource entry,
    Uri book,
    CoverRenderer renderer,
    bool Function() current,
  ) {
    final source = entry.source;
    final image = imageFor(source, book);
    if (image == null || !current()) return Future.value();
    final key = (entry, image);
    final hit = _preview.remove(key);
    if (hit != null) {
      _preview[key] = hit;
      return Future.value(hit);
    }
    final existing = _jobs[key];
    if (existing != null) return existing;
    if (_waiting.length >= 32) return Future.value();
    final result = Completer<Uint8List?>();
    _jobs[key] = result.future;
    _waiting.add(() {
      _render(key, renderer, current).then(result.complete).whenComplete(() {
        _jobs.remove(key);
        _loading--;
        _drain();
      });
    });
    _drain();
    return result.future;
  }

  void _drain() {
    while (_loading < 2 && _waiting.isNotEmpty) {
      _loading++;
      _waiting.removeFirst()();
    }
  }

  Future<Uint8List?> _render(
    _Key key,
    CoverRenderer renderer,
    bool Function() current,
  ) async {
    try {
      if (!current()) return null;
      final raw = await fetch(key.$1.source, key.$2);
      if (raw == null || !current()) return null;
      final small = (await renderer.thumbnail(raw)).asUnmodifiableView();
      if (!current() || small.isEmpty || small.length > 1024 * 1024) {
        return null;
      }
      while (_preview.length >= 48 || _bytes + small.length > 4 * 1024 * 1024) {
        _bytes -= _preview.remove(_preview.keys.first)!.length;
      }
      _preview[key] = small;
      _bytes += small.length;
      return small;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> fetch(Source source, Uri image) async {
    final uri = sourceUrl(image.toString(), origin: source.base);
    final data = await _load(source, uri);
    return data.isEmpty || data.length > 4 * 1024 * 1024 ? null : data;
  }
}
