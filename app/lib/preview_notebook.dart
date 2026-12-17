part of 'preview.dart';

/// In-memory browser fixture. Native builds validate anchors and revisions in Rust.
mixin _PreviewNotebook implements Notebook {
  Map<int, List<Chapter>> get _text;
  final _notes = <int, Note>{};
  int _nextNote = 0;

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
    if (_text[bookId]![index].text.substring(start, end) != quote) {
      throw StateError('Stale selection.');
    }
    final id = ++_nextNote;
    return _notes[id] = (
      id: id,
      bookId: bookId,
      index: index,
      start: start,
      end: end,
      quote: quote,
      note: note,
      color: color,
      revision: 1,
      updatedAt: DateTime.now().millisecondsSinceEpoch / 1000,
      status: null,
    );
  }

  @override
  Future<Note> editNote(Note prior, String note, int color) async {
    if (_notes[prior.id] != prior) throw StateError('Stale note.');
    return _notes[prior.id] = (
      id: prior.id,
      bookId: prior.bookId,
      index: prior.index,
      start: prior.start,
      end: prior.end,
      quote: prior.quote,
      note: note,
      color: color,
      revision: prior.revision + 1,
      updatedAt: DateTime.now().millisecondsSinceEpoch / 1000,
      status: prior.status,
    );
  }

  @override
  Future<void> deleteNote(Note prior) async {
    if (_notes[prior.id] != prior) throw StateError('Stale note.');
    _notes.remove(prior.id);
  }

  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async => _notes.values
      .where((n) => n.bookId == bookId && (index == null || index == n.index))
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
    final matches = <TextHit>[];
    final pattern = RegExp(
      RegExp.escape(query),
      caseSensitive: false,
      unicode: true,
    );
    for (final (i, part) in _text[bookId]!.indexed) {
      if (index != null && index != i || i < (from?.chapter ?? 0)) continue;
      for (final m in pattern.allMatches(
        part.text,
        from?.chapter == i ? from!.offset : 0,
      )) {
        if (matches.length == limit) {
          return (hits: matches, next: (chapter: i, offset: m.start));
        }
        matches.add((
          index: i,
          title: part.title,
          start: m.start,
          end: m.end,
          excerpt: part.text.substring(
            (m.start - 42).clamp(0, m.start),
            (m.end + 42).clamp(m.end, part.text.length),
          ),
        ));
      }
    }
    return (hits: matches, next: null);
  }
}
