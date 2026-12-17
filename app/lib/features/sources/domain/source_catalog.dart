import 'source.dart';

/// File formats are selected by the trusted installation, never a book URL.
/// Encoded plugin keys are local identifiers and must stay off the network.
class SourceCatalog implements OrderedCatalog {
  const SourceCatalog({required this.html, required this.scripts});
  final Catalog html;
  final Catalog scripts;

  Catalog _catalog(Source source, [Uri? key]) {
    if (source.script != null) return scripts;
    if (key?.path.startsWith('/.nextreader/') == true) {
      throw const SourceFailure('Reinstall the matching JavaScript extension.');
    }
    return html;
  }

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) =>
      _catalog(source).browse(source, query, page);
  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    final target = _catalog(source);
    if (target is! OrderedCatalog || !source.orders.contains(order)) {
      throw const SourceFailure('This listing is unavailable.');
    }
    return target.browseOrdered(source, order, page);
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) =>
      _catalog(source, book.url).details(source, book);
  @override
  Future<String> read(Source source, RemoteChapter chapter) =>
      _catalog(source, chapter.url).read(source, chapter);
}
