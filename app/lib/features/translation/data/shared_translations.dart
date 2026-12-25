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
    } on SharingFailure {
      rethrow;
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
  Future<String> endpoint() =>
      _run((db) => api.communityTranslationEndpoint(db: db));

  @override
  Future<void> health(String approvedEndpoint) => _run(
    (db) => api.communityTranslationHealth(
      db: db,
      approvedEndpoint: approvedEndpoint,
    ),
  );

  @override
  Future<SharedChapter> prepare(int bookId, int chapterIndex) =>
      _run((db) async {
        final chapter = await api.communityTranslationPrepare(
          db: db,
          dir: await wasmSourcesDirectory(),
          bookId: bookId,
          chapterIndex: chapterIndex,
        );
        return (
          bookId: bookId,
          chapterIndex: chapterIndex,
          revision: chapter.revision,
          endpoint: chapter.endpoint,
          identity: chapter.identity,
          mature: chapter.mature,
          unclassified: chapter.unclassified,
          sourceIdentity: chapter.sourceIdentity,
          savedJob: chapter.savedJob,
          savedEngine: chapter.savedEngine,
          title: chapter.title,
          author: chapter.author,
          chapter: chapter.chapter,
          savedText: chapter.saved?.text,
          savedLanguage: chapter.saved?.targetLang,
        );
      });

  @override
  Future<List<SharedEdition>> run(
    SharedChapter chapter, {
    required SharingAction action,
    required String target,
    required SharingOptions options,
    SharedEdition? edition,
    String? foregroundJob,
    bool Function()? stillApproved,
  }) => _run((db) async {
    final dir = await wasmSourcesDirectory();
    if (stillApproved?.call() == false ||
        foregroundJob != null &&
            (stillApproved == null ||
                action != SharingAction.share ||
                !options.autoShare ||
                chapter.sourceIdentity.isEmpty ||
                foregroundJob.isEmpty ||
                foregroundJob != chapter.savedJob ||
                chapter.mature ||
                chapter.unclassified ||
                options.contributor.trim().isEmpty)) {
      throw const SharingFailure(SharingIssue.denied);
    }
    final rows = await api.communityTranslationRun(
      db: db,
      dir: dir,
      request: wire.CommunityTranslationRequest(
        allowMature:
            options.showMature && (chapter.mature || chapter.unclassified),
        bookId: chapter.bookId,
        chapterIndex: chapter.chapterIndex,
        revision: chapter.revision,
        endpoint: chapter.endpoint,
        identity: chapter.identity,
        targetLanguage: target,
        action: foregroundJob == null ? action.name : 'shareSaved',
        id: foregroundJob ?? edition?.id ?? '',
        contributorName: action == SharingAction.share
            ? options.contributor
            : '',
        minimumRating: options.minimumRating,
        previewHash: foregroundJob != null
            ? chapter.sourceIdentity
            : action == SharingAction.save
            ? edition?.previewHash ?? ''
            : '',
        approved: true,
      ),
    );
    return [
      for (final row in rows)
        (
          id: row.id,
          engine: row.engineId,
          from: row.sourceLanguage,
          to: row.targetLanguage,
          rating: row.rating,
          downloads: row.downloadCount,
          contributor: row.contributorName,
          text: row.text,
          previewHash: row.previewHash,
        ),
    ];
  });
}
