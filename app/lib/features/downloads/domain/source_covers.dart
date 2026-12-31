import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';

abstract interface class CoverRenderer {
  Future<Uint8List?> coverPreview(Source source, Uri image);
}

typedef _Key = (CoverRenderer, InstalledSource, Uri, int);

final class _CoverSession {
  int revision = 0;
  final changes = StreamController<void>.broadcast();
}

final class _Pending {
  final done = Completer<Uint8List?>();
  final views = <bool Function()>[];

  bool get needed {
    views.removeWhere((view) => !view());
    return views.isNotEmpty;
  }
}

/// Track candidate locations and visible views only. Rust authorizes requests,
/// fetches source images and owns the thumbnail cache across screens.
final class SourceCovers {
  SourceCovers(this._load);
  final Future<Uint8List> Function(Source, Uri) _load;
  final _candidates = <(Source, Uri), Uri>{};
  final _jobs = <_Key, _Pending>{};
  final _waiting = Queue<_Key>();
  int _loading = 0;

  // A cookie update can happen while a comparison is awaiting verification.
  // Refresh only its artwork, keeping the installation and comparison alive.
  final _sessions = Expando<_CoverSession>();
  _CoverSession _session(Source source) =>
      _sessions[source] ??= _CoverSession();

  int sessionRevision(Source source) => _sessions[source]?.revision ?? 0;
  Stream<void> sessionChanges(Source source) => _session(source).changes.stream;

  void sessionChanged(Source source) {
    final session = _session(source);
    session.revision++;
    session.changes.add(null);
  }

  void remember(Source source, Uri book, Uri image) {
    try {
      // A guest may identify a work by a slug. Keep that key verbatim.
      // Only the separately approved image is ever fetched for a preview.
      if (book.hasScheme || book.hasAuthority) {
        sourceUrl(book.toString(), origin: source.base);
      } else if (book.path.isEmpty || book.toString().length > 4096) {
        return;
      }
      final key = (source, book);
      final safe = sourceCover(source, image.toString());
      _candidates.remove(key);
      if (_candidates.length >= 1024) _candidates.remove(_candidates.keys.first);
      _candidates[key] = safe;
    } on FormatException {
      return;
    }
  }

  Uri? imageFor(Source source, Uri book) => _candidates[(source, book)];

  Future<Uint8List?> preview(
    InstalledSource entry,
    Uri book,
    CoverRenderer renderer,
    bool Function() current,
  ) async {
    final image = imageFor(entry.source, book);
    if (image == null || !current()) return null;
    final revision = sessionRevision(entry.source);
    bool visible() =>
        current() &&
        revision == sessionRevision(entry.source) &&
        imageFor(entry.source, book) == image;
    final key = (renderer, entry, image, revision);
    var job = _jobs[key];
    if (job == null) {
      if (_waiting.length >= 128) {
        // Check the whole queue only when a new card needs a free slot.
        _waiting.removeWhere((key) {
          if (_jobs[key]!.needed) return false;
          _jobs.remove(key)!.done.complete();
          return true;
        });
        if (_waiting.length >= 128) return null;
      }
      job = _jobs[key] = _Pending();
      _waiting.add(key);
    }
    job.views.add(visible);
    _drain();
    final bytes = await job.done.future;
    return visible() ? bytes : null;
  }

  // Keep the native bridge available to interactive operations while scrolling.
  void _drain() {
    while (_loading < 8 && _waiting.isNotEmpty) {
      final key = _waiting.removeFirst();
      final job = _jobs[key]!;
      if (!job.needed) {
        _jobs.remove(key);
        job.done.complete();
        continue;
      }
      _loading++;
      unawaited(_render(key, job));
    }
  }

  Future<void> _render(_Key key, _Pending job) async {
    try {
      final bytes = await key.$1.coverPreview(key.$2.source, key.$3);
      job.done.complete(bytes?.asUnmodifiableView());
    } catch (_) {
      // Optional artwork always falls back to the existing book placeholder.
      job.done.complete();
    } finally {
      _jobs.remove(key);
      _loading--;
      _drain();
    }
  }

  Future<Uint8List?> fetch(Source source, Uri image) async {
    final uri = sourceCover(source, image.toString());
    final revision = sessionRevision(source);
    final data = await _load(source, uri);
    if (revision != sessionRevision(source)) return null;
    return data.isEmpty || data.length > 4 * 1024 * 1024 ? null : data;
  }
}
