enum SimilarScope { same, other, all }

enum SimilarMatch { name, genre, category }

final class SimilarOptions {
  const SimilarOptions({
    this.enabled = false,
    this.exploreOnly = true,
    this.source = SimilarScope.same,
    this.match = SimilarMatch.name,
    this.limit = 10,
  });

  final bool enabled;
  final bool exploreOnly;
  final SimilarScope source;
  final SimilarMatch match;
  final int limit;

  SimilarOptions copyWith({
    bool? enabled,
    bool? exploreOnly,
    SimilarScope? source,
    SimilarMatch? match,
    int? limit,
  }) => SimilarOptions(
    enabled: enabled ?? this.enabled,
    exploreOnly: exploreOnly ?? this.exploreOnly,
    source: source ?? this.source,
    match: match ?? this.match,
    limit: limit ?? this.limit,
  );
}

abstract interface class SimilarTitleRepository {
  Future<List<int>> similarTitleIds({
    required int? bookId,
    required String title,
    required String? sourceId,
    required List<String> genres,
    required List<String> visibleSources,
    required SimilarOptions options,
  });
}

final class SimilarPlan {
  const SimilarPlan({required this.terms, required this.sourceIds});
  final List<String> terms;
  final List<String> sourceIds;
}

abstract interface class SimilarCatalog {
  Future<SimilarPlan> planSimilar({
    required String title,
    required String? sourceId,
    required List<String> visibleSources,
    required SimilarOptions options,
  });

  Future<List<int>> rankSimilar({
    required String title,
    required String? sourceId,
    required String? originalUrl,
    required List<String> sourceIds,
    required SimilarOptions options,
    required List<({String sourceId, String url, String title})> matches,
  });
}
