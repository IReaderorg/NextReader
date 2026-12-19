import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../sources/domain/source.dart';

typedef RefreshTarget = ({
  int bookId,
  int revision,
  String sourceId,
  RemoteBook book,
});
typedef RefreshResult = ({Book book, int added});
typedef RefreshReport = ({int added, int failed, int checked});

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

  /// Active links only, in requested order, for up to 128 library IDs.
  Future<List<RefreshTarget>> refreshTargets(List<int> bookIds);
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  );
  Future<int> evictLinked(int id, int revision, List<Uri> urls);

  /// The added count belongs to this commit, even if another refresh ran.
  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  );
  Future<Book> saveCover(int id, int revision, Uri url, Uint8List bytes);
}
