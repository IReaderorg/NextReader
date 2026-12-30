import 'dart:typed_data';

import 'source.dart';
import 'source_attachments.dart' show SourceAttachment;

typedef IllustratedChapter = ({String key, String title, String? direction});
typedef IllustratedPage = ({
  String id,
  String key,
  int width,
  int height,
  String? alt,
  List<String> beforeText,
  List<String> afterText,
});
typedef IllustratedPlan = ({
  IllustratedChapter chapter,
  List<IllustratedPage> pages,
  bool textOmitted,
  List<String> origins,
  SourceAttachment? download,
});

typedef IllustratedIndex = ({
  List<IllustratedChapter> chapters,
  List<String> origins,
  String? token,
});

typedef IllustratedRequest<T> = ({
  Future<T> result,
  Future<void> Function() cancel,
});

typedef IllustratedLink = ({int bookId, int revision, int ordinal});
typedef OpenIllustrations = ({
  IllustratedPlan? plan,
  IllustratedProgress? progress,
  bool cached,
});

/// The exact remote chapter chosen in a catalog or a reviewed library link.
/// An empty origin list permits a cache-only lookup, never a network request.
abstract interface class SelectedIllustratedSource
    implements IllustratedSource, IllustratedPageLookup {
  IllustratedRequest<OpenIllustrations> openIllustratedChapter(
    Source source,
    Uri book,
    RemoteChapter chapter, {
    String? bookTitle,
    required IllustratedLink? link,
    required List<String> approvedOrigins,
    required bool adultConsent,
    required bool privateReading,
    required bool Function() current,
  });

  @override
  IllustratedRequest<Uint8List> requestIllustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
    bool trim = false,
  });
}

/// A session grants anonymous header and selected page-list lookups only.
/// Image requests and saving remain separate reader decisions.
abstract interface class IllustratedLookup {
  Future<IllustratedIndex> illustratedIndex(Source source, Uri book);
  IllustratedRequest<IllustratedIndex> resolveIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex review, {
    required bool Function() approved,
  });
  IllustratedRequest<IllustratedPlan> resolveIllustratedPlan(
    Source source,
    Uri book,
    IllustratedIndex index,
    String chapter, {
    required bool Function() approved,
  });
  Future<void> closeIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex index,
  );
}

/// Optional viewport cancellation. An older backend may finish its current
/// read, but the viewer always discards images that have left the viewport.
abstract interface class IllustratedPageLookup {
  IllustratedRequest<Uint8List> requestIllustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  });
}

/// Metadata is available locally. Only an explicitly approved page request
/// may use the network, and page IDs remain opaque outside the engine.
abstract interface class IllustratedSource {
  Future<List<IllustratedChapter>> illustratedChapters(Source source, Uri book);
  Future<IllustratedPlan> illustratedPlan(
    Source source,
    Uri book,
    String chapter,
  );
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  });

  /// One page ID identifies this exact plan, including all of its requests.
  Future<void> closeIllustratedPlan(
    Source source,
    Uri book,
    IllustratedPlan plan,
  );
}

typedef IllustratedPosition = ({
  String chapterKey,
  String pageKey,
  int page,
  int offset,
});

enum IllustratedChange { resume, bookmark, remove }

abstract interface class IllustratedProgressStore {
  /// A reviewed, unsaved work may keep a resume point without bookmarks.
  Future<IllustratedProgress?> illustratedProgress(
    Source source,
    Uri book, {
    int? bookId,
    String? bookTitle,
  });
}

typedef SaveIllustratedPosition = Future<int> Function(
  int revision,
  IllustratedChange change,
  String chapter,
  String pageId,
  int offset,
);

/// Sequence explicit bookmarks and checkpoints for one reader. A conflict
/// retires this snapshot rather than overwriting another reader's position.
final class IllustratedProgress {
  IllustratedProgress({
    required this._revision,
    required this.resume,
    required List<IllustratedPosition> bookmarks,
    required this._save,
    this._confirm,
    this.visitOnly = false,
  }) : _bookmarks = {for (final item in bookmarks) item.chapterKey: item};

  final SaveIllustratedPosition _save;
  final bool visitOnly;
  final Future<String?> Function(int, String, String)? _confirm;
  String? _savedPage;

  /// Return a checked library revision only for this reader's successful save.
  /// An untouched chapter must never authorize overwriting another reader.
  Future<String?> confirmPosition() async {
    final check = _confirm;
    final page = _savedPage;
    final anchor = resume;
    if (check == null || page == null || anchor == null || _failed) return null;
    try {
      return await check(_revision, anchor.chapterKey, page);
    } catch (_) {
      // The next local save keeps its original conflict check.
      return null;
    }
  }

  final Map<String, IllustratedPosition> _bookmarks;
  int _revision;
  bool _failed = false;
  Future<bool>? _pending;
  IllustratedPosition? resume;

  bool get writable => !_failed;
  bool get firstVisitFrame => visitOnly && _savedPage == null;
  Future<bool>? get pending => _pending;
  IllustratedPosition? bookmark(String chapter) => _bookmarks[chapter];

  Future<bool> write(
    IllustratedPosition position,
    String pageId,
    IllustratedChange change, {
    required bool Function() allowed,
  }) {
    final previous = _pending;
    Future<bool> commit() async {
      if (previous != null) await previous;
      if (_failed || !allowed()) return false;
      if (visitOnly && change != IllustratedChange.resume) return false;
      if (!firstVisitFrame &&
          change == IllustratedChange.resume &&
          resume == position) {
        return true;
      }
      try {
        final next = await _save(
          _revision,
          change,
          position.chapterKey,
          pageId,
          position.offset,
        );
        if (next != _revision + 1) {
          throw const SourceFailure(SourceIssue.staleModule);
        }
        _revision = next;
        _savedPage = pageId;
        resume = position;
        if (change == IllustratedChange.bookmark) {
          _bookmarks[position.chapterKey] = position;
        } else if (change == IllustratedChange.remove) {
          _bookmarks.remove(position.chapterKey);
        }
        return true;
      } catch (_) {
        _failed = true;
        return false;
      }
    }

    final pending = commit();
    _pending = pending;
    return pending.whenComplete(() {
      if (identical(_pending, pending)) _pending = null;
    });
  }
}
