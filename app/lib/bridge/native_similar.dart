part of 'native_library.dart';

mixin _NativeSimilar implements SimilarTitleRepository, SimilarCatalog {
  Future<String> get _db;

  wire.SimilarQuery _query(
    String title,
    String? sourceId,
    List<String> visibleSources,
    SimilarOptions options, {
    int? bookId,
    List<String> genres = const [],
  }) => wire.SimilarQuery(
    bookId: bookId,
    title: title,
    sourceId: sourceId,
    genres: genres,
    visibleSources: visibleSources,
    scope: options.source.name,
    mode: options.match.name,
    limit: options.limit,
  );

  @override
  Future<SimilarPlan> planSimilar({
    required String title,
    required String? sourceId,
    required List<String> visibleSources,
    required SimilarOptions options,
  }) async {
    final plan = await api.similarPlan(
      query: _query(title, sourceId, visibleSources, options),
    );
    return SimilarPlan(terms: plan.terms, sourceIds: plan.sourceIds);
  }

  @override
  Future<List<int>> rankSimilar({
    required String title,
    required String? sourceId,
    required String? originalUrl,
    required List<String> sourceIds,
    required SimilarOptions options,
    required List<({String sourceId, String url, String title})> matches,
  }) async => api.similarRank(
    query: _query(title, sourceId, sourceIds, options),
    originalUrl: originalUrl,
    matches: [
      for (final item in matches)
        wire.SimilarCandidate(
          sourceId: item.sourceId,
          url: item.url,
          title: item.title,
        ),
    ],
  );

  @override
  Future<List<int>> similarTitleIds({
    required int? bookId,
    required String title,
    required String? sourceId,
    required List<String> genres,
    required List<String> visibleSources,
    required SimilarOptions options,
  }) async => api.similarTitles(
    db: await _db,
    query: _query(
      title,
      sourceId,
      visibleSources,
      options,
      bookId: bookId,
      genres: genres,
    ),
  );
}
