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
typedef SearchCursor = ({int chapter, int offset});
typedef TextHit = ({
  int index,
  String title,
  int start,
  int end,
  String excerpt,
});
typedef TextResults = ({List<TextHit> hits, SearchCursor? next});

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
