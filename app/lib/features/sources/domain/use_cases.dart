import 'dart:convert';

import 'source.dart';

typedef BookMatch = ({Source source, RemoteBook book});
typedef SourceProblem = ({String? name, SourceIssue issue});
typedef Results = ({
  List<BookMatch> matches,
  List<SourceProblem> errors,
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
    final errors = <SourceProblem>[];
    var next = false;
    final queue = sources.iterator;
    Future<void> worker() async {
      while (cancelled?.call() != true && queue.moveNext()) {
        final source = queue.current;
        if (query.isEmpty && !source.canBrowse) continue;
        if (query.isNotEmpty && !source.canSearch) continue;
        try {
          void check() {
            if (authorized?.call(source) == false) {
              throw const SourceFailure(SourceIssue.changed);
            }
          }

          check();
          final adapter = catalog;
          final List<RemoteBook> books;
          if (order != null && query.isEmpty && sources.length == 1) {
            if (!source.orders.contains(order) || adapter is! OrderedCatalog) {
              throw const SourceFailure(SourceIssue.listUnavailable);
            }
            books = await adapter.browseOrdered(source, order, page);
          } else {
            books = await adapter.browse(source, query, page);
          }
          if (cancelled?.call() == true) return;
          check();
          next = next || books.isNotEmpty;
          matches.addAll(books.map((book) => (source: source, book: book)));
        } catch (error) {
          if (cancelled?.call() == true) return;
          errors.add(
            authorized?.call(source) == false
                ? (name: null, issue: SourceIssue.changed)
                : (name: source.name, issue: SourceFailure.reason(error)),
          );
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
    if (chapters.isEmpty) throw const SourceFailure(SourceIssue.noSelection);
    final copy = <SavedChapter>[];
    var bytes = 0;
    for (final chapter in chapters) {
      if (cancelled()) return;
      final text = await catalog.read(match.source, chapter);
      if (cancelled()) return;
      bytes += utf8.encode(text).length;
      if (bytes > 12 * 1024 * 1024) {
        throw const SourceFailure(SourceIssue.copyLimit);
      }
      copy.add((title: chapter.title, text: text));
      progress(copy.length);
    }
    if (!cancelled()) await save(match.book.title, match.book.author, copy);
  }
}
