import 'library.dart';

typedef OpdsEntry = ({
  String title,
  String author,
  String format,
  String url,
  String host,
});

typedef OpdsPage = ({String title, List<OpdsEntry> entries, String? next});

abstract interface class OpdsCatalog {
  Future<OpdsPage> browseOpds(String url);
  Future<Book> importOpds(OpdsEntry entry);
}
