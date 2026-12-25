import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../../migration/domain/migration.dart' show MigrationRow;
import '../domain/provider_links.dart';

final class EngineProviderLinks
    implements ProviderLinksRepository, ProviderRecoveryRepository {
  EngineProviderLinks(String? database) : _database = EngineDatabase(database);
  final EngineDatabase _database;

  Future<T> _run<T>(String operation, Future<T> Function(String) call) async {
    try {
      return await call(await _database.path);
    } on ProviderLinkFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'migration.invalid' => ProviderLinkIssue.invalid,
        'migration.limit' => ProviderLinkIssue.limit,
        'migration.stale' => ProviderLinkIssue.stale,
        'profile.damaged' => ProviderLinkIssue.damaged,
        _ => ProviderLinkIssue.unavailable,
      };
      Error.throwWithStackTrace(
        ProviderLinkFailure(issue, error, operation),
        stack,
      );
    }
  }

  ProviderState _state(wire.ProviderState state) => ProviderState(
    bookId: state.bookId,
    workKey: state.workKey,
    revision: state.revision,
    editions: state.editions.map(
      (row) => ProviderEdition(
        key: row.key,
        kind: row.kind,
        title: row.title,
        language: row.language,
        translationGroup: row.translationGroup,
        preferred: row.preferred,
        sourceId: row.sourceId,
        bookUrl: row.bookUrl,
        localBookId: row.localBookId,
        aliases: List.unmodifiable(row.aliases),
        externalIds: List.unmodifiable(
          row.externalIds.map((id) => (scheme: id.scheme, value: id.value)),
        ),
      ),
    ),
  );

  wire.ProviderEdition _edition(ProviderEdition entry) => wire.ProviderEdition(
    key: entry.key,
    kind: entry.kind,
    title: entry.title,
    language: entry.language,
    translationGroup: entry.translationGroup,
    preferred: entry.preferred,
    sourceId: entry.sourceId,
    bookUrl: entry.bookUrl,
    localBookId: entry.localBookId,
    aliases: List.of(entry.aliases),
    externalIds: [
      for (final id in entry.externalIds)
        wire.ProviderExternalId(scheme: id.scheme, value: id.value),
    ],
  );

  List<ProviderMatch> _matches(List<wire.ProviderMatch> rows) =>
      List.unmodifiable(
        rows.map(
          (row) => (
            bookId: row.bookId,
            key: row.key,
            kind: row.kind,
            title: row.title,
          ),
        ),
      );

  @override
  Future<ProviderState> load(int bookId) => _run(
    'providerLinks',
    (db) async => _state(await api.providerLinks(db: db, bookId: bookId)),
  );

  @override
  Future<ProviderReview> preview(ProviderState draft) =>
      _run('previewProviderLinks', (db) async {
        final original = wire.ProviderDraft(
          bookId: draft.bookId,
          revision: draft.revision,
          editions: draft.editions.map(_edition).toList(growable: false),
        );
        final review = await api.previewProviderLinks(db: db, draft: original);
        return (
          state: _state(review.state),
          matches: _matches(review.matches),
          apply: () => _run(
            'applyProviderLinks',
            (db) async => _state(
              await api.applyProviderLinks(
                db: db,
                draft: original,
                token: review.token,
              ),
            ),
          ),
        );
      });

  @override
  Future<List<ProviderMatch>> resolve(ProviderIdentifier id) => _run(
    'resolveExternalId',
    (db) async => _matches(
      await api.resolveExternalId(
        db: db,
        scheme: id.scheme,
        value: id.value,
      ),
    ),
  );

  @override
  Future<ProviderRecoveryPlan> previewRecovery({
    required int bookId,
    required String editionKey,
    required int start,
    required Map<int, int?> choices,
  }) => _run('previewProviderRecovery', (db) async {
    final draft = wire.ProviderRecoveryDraft(
      bookId: bookId,
      editionKey: editionKey,
      start: start,
      choices: [
        for (final entry in choices.entries)
          wire.MigrationChoice(index: entry.key, targetIndex: entry.value),
      ],
    );
    final review = await api.previewProviderRecovery(db: db, draft: draft);
    if (review.providerBookId == bookId ||
        (review.nextStart != null && review.nextStart! <= start)) {
      throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    }
    return (
      providerBookId: review.providerBookId,
      providerTitle: review.providerTitle,
      rows: List<MigrationRow>.unmodifiable([
        for (final row in review.rows)
          (
            index: row.index,
            title: row.title,
            available: row.available,
            bookmarked: row.bookmarked,
            wasRead: row.wasRead,
            notes: row.notes,
            targetIndex: row.targetIndex,
            reason: row.reason,
          ),
      ]),
      matched: review.matched,
      unmatched: review.unmatched,
      nextStart: review.nextStart,
      apply: () => _run<void>('applyProviderRecovery', (db) async {
        final saved = await api.applyProviderRecovery(
          db: db,
          draft: draft,
          token: review.token,
        );
        if (saved.id != bookId) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
      }),
    );
  });
}
