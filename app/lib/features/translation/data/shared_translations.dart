import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../storage/domain/sync_config.dart';
import '../domain/shared_translation.dart';

final class EngineSharedTranslations implements SharedTranslations {
  EngineSharedTranslations(this.config, {String? database})
      : _database = EngineDatabase(database);

  final SyncConfigStore config;
  final EngineDatabase _database;

  Future<T> _run<T>(Future<T> Function(String) action) async {
    try {
      await config.load();
      return await action(await _database.path);
    } catch (error, stack) {
      const prefix = 'community_translation:';
      final code = error.toString();
      final issue = code.startsWith(prefix)
          ? SharingIssue.values.asNameMap()[code.substring(prefix.length)]
          : null;
      Error.throwWithStackTrace(
        SharingFailure(issue ?? SharingIssue.unavailable, error),
        stack,
      );
    }
  }

  @override
  Future<String> endpoint() => _run((db) => api.communityTranslationEndpoint(db: db));

  @override
  Future<void> health(String approvedEndpoint) => _run(
    (db) => api.communityTranslationHealth(db: db, approvedEndpoint: approvedEndpoint),
  );

  @override
  Future<SharedChapter> prepare(int bookId, int chapterIndex) => _run((db) async {
    final chapter = await api.communityTranslationPrepare(
      db: db, dir: await wasmSourcesDirectory(), bookId: bookId, chapterIndex: chapterIndex,
    );
    return (
      bookId: bookId, chapterIndex: chapterIndex,
      revision: chapter.revision, endpoint: chapter.endpoint, identity: chapter.identity,
      mature: chapter.mature, unclassified: chapter.unclassified,
      title: chapter.title, author: chapter.author, chapter: chapter.chapter,
      savedText: chapter.saved?.text, savedLanguage: chapter.saved?.targetLang,
    );
  });

  @override
  Future<List<SharedEdition>> run(
    SharedChapter chapter, {
    required SharingAction action,
    required String target,
    required SharingOptions options,
    SharedEdition? edition,
  }) => _run((db) async {
    final rows = await api.communityTranslationRun(
      db: db, dir: await wasmSourcesDirectory(),
      request: wire.CommunityTranslationRequest(
        allowMature: options.showMature && (chapter.mature || chapter.unclassified),
        bookId: chapter.bookId, chapterIndex: chapter.chapterIndex,
        revision: chapter.revision, endpoint: chapter.endpoint, identity: chapter.identity,
        targetLanguage: target, action: action.name, id: edition?.id ?? '',
        contributorName: action == SharingAction.share ? options.contributor : '',
        minimumRating: options.minimumRating,
        previewHash: action == SharingAction.save ? edition?.previewHash ?? '' : '',
        approved: true,
      ),
    );
    return [
      for (final row in rows) (
        id: row.id, engine: row.engineId, from: row.sourceLanguage,
        to: row.targetLanguage, rating: row.rating, downloads: row.downloadCount,
        contributor: row.contributorName, text: row.text, previewHash: row.previewHash,
      ),
    ];
  });
}
