/// All offsets are half-open UTF-16 ranges in the original chapter text.
typedef Note = ({
  int id,
  int bookId,
  int index,
  int start,
  int end,
  String quote,
  String note,
  int color,
  int revision,
  double updatedAt,
  String? status,
});

/// A display anchor carries only the quoted text needed to confirm its location.
/// Unresolvable rows keep their page slot with a null quote.
/// Original half-open UTF-16 range to its start in one prepared chapter.
/// The engine returns only unchanged quotes with unchanged UTF-16 lengths.
typedef PreparedOffsets = Map<(int, int), int>;

typedef HighlightAnchor = ({
  int id,
  int start,
  int end,
  int color,
  double updatedAt,
  String? quote,
});

abstract interface class ChapterHighlightReader {
  Future<List<HighlightAnchor>> chapterHighlights(
    int bookId,
    int index, {
    required int offset,
    required int limit,
  });
}

typedef SearchCursor = ({int chapter, int offset});
typedef TextHit = ({
  int index,
  String title,
  int start,
  int end,
  String excerpt,
});
typedef TextResults = ({List<TextHit> hits, SearchCursor? next});

typedef NotebookBookmark = ({
  int index,
  String title,
  bool available,
  bool wasRead,
});

enum NotebookIndexIssue { upgrade }

/// Whole-book filtering before pagination. The regular notebook remains
/// usable with older adapters that provide only a single page of results.
abstract interface class NotebookIndex {
  Future<List<Note>> findNotes(
    int bookId, {
    required String query,
    int? index,
    int? color,
    bool notesOnly = false,
    int offset = 0,
    int limit = 50,
  });

  Future<List<NotebookBookmark>> findBookmarks(
    int bookId, {
    required String query,
    int offset = 0,
    int limit = 50,
  });
}

enum NotebookExportIssue implements Exception {
  empty,
  limit,
  changed,
  unsupported,
  failed,
}

/// Export all matches in one snapshot. Recheck session access before saving.
abstract interface class NotebookExporter {
  Future<bool> exportNotebook(
    int bookId, {
    required bool markdown,
    required bool bookmarks,
    required String query,
    int? index,
    int? color,
    bool notesOnly = false,
    required bool Function() current,
  });
}

abstract interface class Notebook {
  Future<Note> annotate(
    int bookId,
    int index,
    int start,
    int end,
    String quote,
    String note,
    int color,
  );
  Future<Note> editNote(Note prior, String note, int color);
  Future<void> deleteNote(Note prior);
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  });
  Future<TextResults> searchText(
    int bookId,
    String query, {
    int? index,
    SearchCursor? from,
    int limit = 50,
  });
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  });
}
