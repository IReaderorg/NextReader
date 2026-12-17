import '../../library/domain/library.dart';
import '../../sources/domain/source.dart';

typedef LinkedBook = ({String sourceId, BookDetails details});

abstract interface class LinkedLibrary implements LibraryRepository {
  Future<Book> linkSource(String sourceId, BookDetails details);
  Future<LinkedBook?> linkedBook(int id);
  Future<List<int>> linkedIds();
  Future<void> storeDownload(int id, Uri url, String text);
  Future<void> evictDownload(int id, Uri url);
  Future<int> evictChapters(int id, List<Uri> urls);
}
