import 'library.dart';

typedef OpdsEntry = ({
  String title,
  String author,
  String format,
  String url,
  String host,
});

typedef OpdsPage = ({String title, List<OpdsEntry> entries, String? next});

typedef OpdsSaved = ({String revision, List<String> urls});

enum OpdsSaveIssue { stale, invalid, limit, storage, unsupported }

abstract interface class SavedOpdsCatalogs {
  /// Hosts predating local catalog shortcuts return null.
  Future<OpdsSaved?> savedCatalogs();
  Future<OpdsSaved> changeSavedCatalog(
    String url, {
    required bool remove,
    required String revision,
  });
}

abstract interface class OpdsCatalog {
  Future<OpdsPage> browseOpds(String url);
  Future<Book> importOpds(OpdsEntry entry);
}

/// Cancellation is a request. Only a null result confirms that work stopped.
/// A book committed before cancellation took effect still belongs to the reader.
typedef OpdsRequest<T> = ({
  Future<T?> result,
  Future<void> Function() cancel,
});

abstract interface class CancellableOpdsCatalog implements OpdsCatalog {
  OpdsRequest<OpdsPage> browseRequest(String url);
  OpdsRequest<Book> importRequest(OpdsEntry entry);
}
