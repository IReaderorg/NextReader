part of 'native_library.dart';

mixin _NativeSimilar implements SimilarTitleRepository {
  Future<String> get _db;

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
    query: wire.SimilarQuery(
      bookId: bookId,
      title: title,
      sourceId: sourceId,
      genres: genres,
      visibleSources: visibleSources,
      scope: options.source.name,
      mode: options.match.name,
      limit: options.limit,
    ),
  );
}
