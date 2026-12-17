import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../sources/domain/source.dart';

class LinkedBook {
  LinkedBook({
    required this.sourceId,
    required this.details,
    this.revision = 0,
    List<int>? ordinals,
  }) : byIndex = Map.unmodifiable({
         for (final (i, chapter) in details.chapters.indexed)
           (ordinals?[i] ?? i): chapter,
       });
  final String sourceId;
  final BookDetails details;
  final int revision;

  /// Sparse after switching sources. A missing ordinal stays local-only.
  final Map<int, RemoteChapter> byIndex;
}

abstract interface class LinkedLibrary implements LibraryRepository {
  Future<Book> linkSource(String sourceId, BookDetails details);
  Future<LinkedBook?> linkedBook(int id);
  Future<List<int>> linkedIds();
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  );
  Future<int> evictLinked(int id, int revision, List<Uri> urls);
  Future<Book> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  );
  Future<Book> saveCover(int id, int revision, Uri url, Uint8List bytes);
}
