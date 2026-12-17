import 'registry.dart';
import 'source.dart';

/// File formats are selected by the trusted installation, never a book URL.
/// Encoded plugin keys are local identifiers and must stay off the network.
class SourceCatalog implements OrderedCatalog {
  const SourceCatalog({
    required this.html,
    required this.scripts,
    required this.registry,
  });
  final Catalog html;
  final Catalog scripts;

  final SourceRegistry registry;

  Future<T> _perform<T>(
    Source source,
    Future<T> Function(Catalog) work, [
    Uri? key,
  ]) async {
    await registry.load();
    final entry = registry.find(source.id);
    if (entry == null || !entry.enabled || !identical(entry.source, source)) {
      throw const SourceFailure('Install or enable this source in Extensions.');
    }
    final result = await work(_catalog(source, key));
    if (!identical(entry, registry.find(source.id))) {
      throw const SourceFailure('The source changed. Try again.');
    }
    return result;
  }

  Catalog _catalog(Source source, [Uri? key]) {
    if (source.script != null) return scripts;
    if (key?.path.startsWith('/.nextreader/') == true) {
      throw const SourceFailure('Reinstall the matching JavaScript extension.');
    }
    return html;
  }

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) =>
      _perform(source, (target) => target.browse(source, query, page));
  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) => _perform(source, (target) {
    if (target is! OrderedCatalog || !source.orders.contains(order)) {
      throw const SourceFailure('This listing is unavailable.');
    }
    return target.browseOrdered(source, order, page);
  });

  @override
  Future<BookDetails> details(Source source, RemoteBook book) =>
      _perform(source, (target) => target.details(source, book), book.url);
  @override
  Future<String> read(Source source, RemoteChapter chapter) =>
      _perform(source, (target) => target.read(source, chapter), chapter.url);
}
