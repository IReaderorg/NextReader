import 'package:nextreader/features/library/domain/notebook.dart';

class MemoryNotebook implements Notebook {
  final entries = <Note>[];
  final pages = <TextResults>[];
  final searches = <({int? index, String query, SearchCursor? from})>[];
  bool stale = false;
  @override
  Future<Note> annotate(
    int bookId,
    int index,
    int start,
    int end,
    String quote,
    String note,
    int color,
  ) async {
    final saved = (
      id: entries.length + 1,
      bookId: bookId,
      index: index,
      start: start,
      end: end,
      quote: quote,
      note: note,
      color: color,
      revision: 1,
      updatedAt: 1.0,
      status: null,
    );
    entries.add(saved);
    return saved;
  }

  @override
  Future<Note> editNote(Note prior, String note, int color) async {
    if (stale) throw StateError('private diagnostic');
    final edited = (
      id: prior.id,
      bookId: prior.bookId,
      index: prior.index,
      start: prior.start,
      end: prior.end,
      quote: prior.quote,
      note: note,
      color: color,
      revision: prior.revision + 1,
      updatedAt: 2.0,
      status: prior.status,
    );
    entries[entries.indexOf(prior)] = edited;
    return edited;
  }

  @override
  Future<void> deleteNote(Note prior) async {
    if (stale) throw StateError('private diagnostic');
    entries.remove(prior);
  }

  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async => entries
      .where((e) => e.bookId == bookId && (index == null || e.index == index))
      .skip(offset)
      .take(limit)
      .toList();
  @override
  Future<TextResults> searchText(
    int bookId,
    String query, {
    int? index,
    SearchCursor? from,
    int limit = 50,
  }) async {
    searches.add((index: index, query: query, from: from));
    return pages.removeAt(0);
  }

  @override
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  }) => throw UnimplementedError();
}
