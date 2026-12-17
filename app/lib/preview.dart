import 'dart:typed_data';

import 'features/library/domain/library.dart';

LibraryRepository createLibrary() => PreviewLibrary();

/// Only reachable through the browser preview and tests.
class PreviewLibrary implements LibraryRepository {
  PreviewLibrary({bool empty = false}) {
    if (!empty) {
      _add(
        'An Atlas of Rain',
        'Ellis Park',
        'At the weather station, the maps were stored in a chest of shallow drawers.',
      );
      _add(
        'Wild Orchard',
        'Inez Rowe',
        'On the first warm day in March we carried the kitchen table into the orchard.',
      );
      _sample();
    }
  }
  final _shelf = <int, Book>{};
  final _text = <int, List<Chapter>>{};
  final _marks = <(int, int)>{};
  int _next = 0;

  Book _sample() => _add(
    'The Night Ferry',
    'Nora Vale',
    'The last ferry left the island at eleven. At eleven fifteen, with the pier lights already out, Mara heard a bicycle bell halfway across the water.\n\nShe set her mug on the ticket counter. A single lamp was coming towards her, bobbing with the slow, uneven rhythm of somebody pedalling uphill.',
  );

  Book _add(String title, String author, String text) => _insert(
    title,
    author,
    [
      (title: 'Chapter 1', text: text),
      (title: 'Chapter 2', text: 'By morning the air was as still as the sea.'),
    ],
  );

  Book _insert(String title, String author, List<Chapter> chapters) {
    final id = ++_next;
    _text[id] = chapters;
    return _shelf[id] = Book(
      id: id,
      title: title,
      author: author,
      count: chapters.length,
    );
  }

  @override
  Future<List<Book>> books() async => _shelf.values.toList();
  @override
  Future<Book> importBook() async => _sample();
  @override
  Future<Book> saveBook(
    String title,
    String author,
    List<Chapter> chapters,
  ) async => _insert(title, author, chapters);
  @override
  Future<Uint8List?> cover(int id) async => null;
  @override
  Future<List<ChapterInfo>> contents(int id) async => [
    for (final (i, ch) in _text[id]!.indexed)
      (title: ch.title, bookmarked: _marks.contains((id, i))),
  ];
  @override
  Future<Chapter> read(int id, int chapter) async => _text[id]![chapter];

  void _update(int id, {int? chapter, double? progress, bool? favorite}) {
    final b = _shelf[id]!;
    _shelf[id] = Book(
      id: id,
      title: b.title,
      author: b.author,
      count: b.count,
      chapter: chapter ?? b.chapter,
      progress: progress ?? b.progress,
      lastRead: chapter == null
          ? b.lastRead
          : DateTime.now().millisecondsSinceEpoch / 1000,
      favorite: favorite ?? b.favorite,
    );
  }

  @override
  Future<void> position(int id, int chapter, double progress) async =>
      _update(id, chapter: chapter, progress: progress);

  @override
  Future<void> bookmark(int id, int chapter, bool value) async {
    if (value) {
      _marks.add((id, chapter));
    } else {
      _marks.remove((id, chapter));
    }
  }

  @override
  Future<void> favorite(int id, bool value) async =>
      _update(id, favorite: value);
  @override
  Future<void> remove(int id) async {
    _shelf.remove(id);
    _text.remove(id);
    _marks.removeWhere((key) => key.$1 == id);
  }

  @override
  Future<bool> export(Book book) async =>
      throw UnsupportedError('Export requires the native app.');
}
