import 'dart:convert';

import 'source.dart';

typedef BookMatch = ({Source source, RemoteBook book});
typedef Results = ({
  List<BookMatch> matches,
  List<String> errors,
  bool hasNext,
});

class FindBooks {
  const FindBooks(this.catalog);
  final Catalog catalog;

  Future<Results> call(
    List<Source> sources,
    String query,
    int page, {
    bool Function()? cancelled,
    SourceOrder? order,
    bool Function(Source)? authorized,
  }) async {
    final matches = <BookMatch>[];
    final errors = <String>[];
    var next = false;
    final queue = sources.iterator;
    Future<void> worker() async {
      while (cancelled?.call() != true && queue.moveNext()) {
        final source = queue.current;
        final rules = query.isEmpty ? source.browse : source.search;
        final pages = source.script != null || (rules?.paginated ?? false);
        if (rules == null && source.script == null || page > 1 && !pages) {
          continue;
        }
        try {
          void check() {
            if (authorized?.call(source) == false) {
              throw const SourceFailure('The source changed. Open it again.');
            }
          }

          check();
          final adapter = catalog;
          final List<RemoteBook> books;
          if (order != null && query.isEmpty && sources.length == 1) {
            if (!source.orders.contains(order) || adapter is! OrderedCatalog) {
              throw const SourceFailure('This listing is unavailable.');
            }
            books = await adapter.browseOrdered(source, order, page);
          } else {
            books = await adapter.browse(source, query, page);
          }
          if (cancelled?.call() == true) return;
          check();
          next = next || (books.isNotEmpty && pages);
          matches.addAll(books.map((book) => (source: source, book: book)));
        } catch (error) {
          final reason = error is SourceFailure
              ? error.message
              : 'Check the catalog rules.';
          errors.add('${source.name} · $reason');
        }
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    return (matches: matches, errors: errors, hasNext: next);
  }
}

class SaveOffline {
  const SaveOffline(this.catalog, this.save);
  final Catalog catalog;
  final SaveBook save;

  Future<void> call(
    BookMatch match,
    List<RemoteChapter> chapters, {
    required void Function(int) progress,
    required bool Function() cancelled,
  }) async {
    if (chapters.isEmpty) throw const SourceFailure('Select a chapter first.');
    final copy = <SavedChapter>[];
    var bytes = 0;
    for (final chapter in chapters) {
      if (cancelled()) return;
      final text = await catalog.read(match.source, chapter);
      if (cancelled()) return;
      bytes += utf8.encode(text).length;
      if (bytes > 12 * 1024 * 1024) {
        throw const SourceFailure(
          'Select fewer chapters. Each saved copy can be up to 12 MB.',
        );
      }
      copy.add((title: chapter.title, text: text));
      progress(copy.length);
    }
    if (!cancelled()) await save(match.book.title, match.book.author, copy);
  }
}
