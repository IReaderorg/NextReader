import 'source.dart';
import 'use_cases.dart';

final class SourceComparisonEntry {
  const SourceComparisonEntry({
    required this.source,
    required this.book,
    required this.titleScore,
    required this.isCurrentSource,
    this.chapterCount,
    this.latestChapter,
    this.error,
  });

  final Source source;
  final RemoteBook book;
  final double titleScore;
  final bool isCurrentSource;
  final int? chapterCount;
  final String? latestChapter;
  final String? error;
}

final class SourceComparisonResult {
  const SourceComparisonResult({
    required this.entries,
    required this.errors,
    required this.searchedSources,
  });

  final List<SourceComparisonEntry> entries;
  final List<String> errors;
  final int searchedSources;
}

final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

String _normalizeTitle(String raw) =>
    raw.toLowerCase().replaceAll(_nonWord, ' ').trim();

/// Computes a [0.0, 1.0] similarity score between a query title and candidate.
double titleSimilarity(String query, String candidate) {
  final a = _normalizeTitle(query);
  final b = _normalizeTitle(candidate);
  if (a.isEmpty || b.isEmpty) return 0;
  if (a == b) return 1.0;
  if (b.contains(a) || a.contains(b)) return 0.85;
  final tokensA = a.split(' ').where((t) => t.isNotEmpty).toSet();
  final tokensB = b.split(' ').where((t) => t.isNotEmpty).toSet();
  if (tokensA.isEmpty || tokensB.isEmpty) return 0;
  final overlap = tokensA.intersection(tokensB).length;
  final union = tokensA.union(tokensB).length;
  return (overlap / union) * 0.8;
}

/// Searches all enabled searchable WASM sources for [title], picks the closest
/// matching book per source, and fetches chapter counts so the reader can see
/// which source has more chapters or newer releases.
Future<SourceComparisonResult> compareBookAcrossSources({
  required String title,
  required List<Source> sources,
  required Catalog catalog,
  String? currentSourceId,
  bool Function()? cancelled,
  void Function(int done, int total)? onProgress,
}) async {
  final searchable = [
    for (final source in sources)
      if (source.canSearch) source,
  ];
  final query = title.trim();
  if (query.isEmpty || searchable.isEmpty) {
    return SourceComparisonResult(
      entries: const [],
      errors: const [],
      searchedSources: searchable.length,
    );
  }

  final found = await FindBooks(catalog)(
    searchable,
    query,
    1,
    cancelled: cancelled,
  );
  if (cancelled?.call() == true) {
    return SourceComparisonResult(
      entries: const [],
      errors: found.errors,
      searchedSources: searchable.length,
    );
  }

  // Pick the best matching candidate per source.
  final bestBySource = <String, ({BookMatch match, double score})>{};
  for (final match in found.matches) {
    final score = titleSimilarity(query, match.book.title);
    final existing = bestBySource[match.source.id];
    if (existing == null || score > existing.score) {
      bestBySource[match.source.id] = (match: match, score: score);
    }
  }

  final candidates = bestBySource.values.toList();
  final entries = <SourceComparisonEntry>[];
  var done = 0;
  final queue = candidates.iterator;

  Future<void> worker() async {
    while (cancelled?.call() != true && queue.moveNext()) {
      final item = queue.current;
      final source = item.match.source;
      final book = item.match.book;
      final isCurrent = source.id == currentSourceId;
      try {
        final details = await catalog.details(source, book);
        if (cancelled?.call() == true) return;
        entries.add(
          SourceComparisonEntry(
            source: source,
            book: book,
            titleScore: item.score,
            isCurrentSource: isCurrent,
            chapterCount: details.chapters.length,
            latestChapter: details.chapters.isEmpty
                ? null
                : details.chapters.last.title,
          ),
        );
      } catch (error) {
        final reason = error is SourceFailure
            ? error.message
            : 'Could not load chapter list.';
        entries.add(
          SourceComparisonEntry(
            source: source,
            book: book,
            titleScore: item.score,
            isCurrentSource: isCurrent,
            error: reason,
          ),
        );
      }
      done++;
      onProgress?.call(done, candidates.length);
    }
  }

  await Future.wait([for (var i = 0; i < 3; i++) worker()]);

  entries.sort((a, b) {
    final countA = a.chapterCount ?? -1;
    final countB = b.chapterCount ?? -1;
    if (countA != countB) return countB.compareTo(countA);
    return b.titleScore.compareTo(a.titleScore);
  });

  return SourceComparisonResult(
    entries: List.unmodifiable(entries),
    errors: List.unmodifiable(found.errors),
    searchedSources: searchable.length,
  );
}
