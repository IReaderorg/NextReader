import 'source.dart';

/// The engine chooses one match per installation and orders the results.
final class SourceComparisonEntry {
  const SourceComparisonEntry({
    required this.source,
    required this.book,
    required this.isCurrentSource,
    this.chapterCount,
    this.latestChapter,
  });

  final Source source;
  final RemoteBook book;
  final bool isCurrentSource;

  /// A missing count means the chapter list could not be loaded.
  final int? chapterCount;
  final String? latestChapter;
}

final class SourceComparisonResult {
  const SourceComparisonResult({
    required this.entries,
    required this.unavailable,
  });

  final List<SourceComparisonEntry> entries;
  final List<Source> unavailable;
}

enum ComparisonIssue { invalid, busy, changed, failed }

final class ComparisonFailure implements Exception {
  const ComparisonFailure(this.issue, [this.cause]);

  final ComparisonIssue issue;
  final Object? cause;
}

abstract interface class SourceComparator {
  /// Returns null when the user leaves the screen or replaces the query.
  Future<SourceComparisonResult?> compare({
    required String title,
    required List<Source> sources,
    required String? currentSourceId,
    required bool Function() cancelled,
    required void Function(int done, int total) onProgress,
  });
}
