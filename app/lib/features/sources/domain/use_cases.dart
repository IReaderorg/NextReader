import 'dart:convert';

import 'source.dart';

typedef BookMatch = ({Source source, RemoteBook book});

/// Display names are not unique. Recovery must use the exact source that
/// failed and drop its identity if the active permission changed.
typedef SourceProblem = ({Source? source, SourceIssue issue});

extension SourceProblemLabel on SourceProblem {
  String? get name => source?.name;
}

typedef Results = ({
  List<BookMatch> matches,
  List<SourceProblem> errors,
  Set<String> nextSources,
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
    Map<String, String> filters = const {},
    bool Function(Source)? authorized,
  }) async {
    final matches = <BookMatch>[];
    final errors = <SourceProblem>[];
    final next = <String>{};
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
          bool? hasNext;
          if (filters.isNotEmpty &&
              (sources.length != 1 || adapter is! FilteredCatalog)) {
            throw const SourceFailure(SourceIssue.listUnavailable);
          }
          if (query.isEmpty &&
              order != null &&
              !source.orders.contains(order)) {
            throw const SourceFailure(SourceIssue.listUnavailable);
          }
          if (adapter is FilteredCatalog) {
            final result = await adapter.browsePage(
              source,
              query,
              page,
              order: order,
              choices: filters,
              cancelled: () =>
                  cancelled?.call() == true ||
                  authorized?.call(source) == false,
            );
            books = result.books;
            hasNext = result.hasNext;
          } else if (order != null && query.isEmpty && sources.length == 1) {
            if (adapter is! OrderedCatalog) {
              throw const SourceFailure(SourceIssue.listUnavailable);
            }
            books = await adapter.browseOrdered(source, order, page);
          } else {
            books = await adapter.browse(source, query, page);
          }
          if (cancelled?.call() == true) return;
          check();
          if (hasNext ?? books.isNotEmpty) next.add(source.id);
          matches.addAll(books.map((book) => (source: source, book: book)));
        } catch (error) {
          if (cancelled?.call() == true) return;
          errors.add(
            authorized?.call(source) == false
                ? (source: null, issue: SourceIssue.changed)
                : (source: source, issue: SourceFailure.reason(error)),
          );
        }
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    return (matches: matches, errors: errors, nextSources: next);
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
    final reader = catalog;
    bool current() => !cancelled();
    for (final chapter in chapters) {
      if (cancelled()) return;
      final String text;
      try {
        text = reader is ScopedCatalog
            ? await reader.read(
                match.source,
                chapter,
                selection: (current: current, whilePresented: current),
              )
            : await reader.read(match.source, chapter);
      } catch (_) {
        if (cancelled()) return;
        rethrow;
      }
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
