import 'dart:math' show Random;
import 'dart:typed_data';

import '../../../bridge/platform_paths.dart' show wasmSourcesDirectory;
import '../../sources/data/source_errors.dart' show sourceAdapterFailure;
import '../../sources/data/source_selection.dart';
import '../../sources/domain/source.dart';
import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../../migration/domain/migration.dart' show MigrationRow;
import '../domain/provider_links.dart';

final class EngineProviderLinks
    implements
        ProviderLinksRepository,
        ProviderTargetRepository,
        ProviderIdentityRepository,
        ProviderRecoveryRepository,
        ProviderOnlineRepository {
  EngineProviderLinks(String? database) : _database = EngineDatabase(database);
  final EngineDatabase _database;

  Future<T> _run<T>(String operation, Future<T> Function(String) call) async {
    try {
      return await call(await _database.path);
    } on SourceFailure {
      rethrow;
    } on ProviderLinkFailure {
      rethrow;
    } catch (error, stack) {
      if (operation.startsWith('providerOnline') &&
          error.toString().startsWith('source.')) {
        Error.throwWithStackTrace(
          sourceAdapterFailure(SourceOperation.read, error),
          stack,
        );
      }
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

  @override
  Future<ProviderIdentity?> sourceIdentity(Source source, Uri book) async {
    if (!source.mayHaveContent) return null;
    try {
      final profile = await wasmSourcesDirectory();
      final row = await api.wasmSourceIdentity(
        dir: profile,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
      );
      if (row == null) return null;
      return (
        kind: row.kind,
        titles: List<String>.unmodifiable(row.titles),
        language: row.language,
        alias: row.alias,
        externalIds: List<ProviderIdentifier>.unmodifiable(
          row.externalIds.map((id) => (scheme: id.scheme, value: id.value)),
        ),
      );
    } catch (error, stack) {
      Error.throwWithStackTrace(
        sourceAdapterFailure(SourceOperation.catalog, error),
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
  Future<List<ProviderTarget>> targets(ProviderState state) =>
      _run('providerTargets', (db) async {
        final rows = await api.providerTargets(
          db: db,
          bookId: state.bookId,
          workKey: state.workKey,
          revision: state.revision,
        );
        return List<ProviderTarget>.unmodifiable([
          for (final row in rows)
            (
              key: row.key,
              localBookId: row.localBookId,
              active: row.active,
              ambiguous: row.ambiguous,
              canSwitch: row.canSwitch,
            ),
        ]);
      });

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
      await api.resolveExternalId(db: db, scheme: id.scheme, value: id.value),
    ),
  );

  @override
  Future<ProviderRecoveryPlan> previewRecovery({
    required int bookId,
    required String editionKey,
    required int start,
    required Map<int, int?> choices,
  }) => _run('previewProviderRecovery', (db) async {
    final draft = _recoveryDraft(bookId, editionKey, start, choices);
    final review = await api.previewProviderRecovery(db: db, draft: draft);
    if (review.providerBookId == bookId ||
        (review.nextStart != null && review.nextStart! <= start)) {
      throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    }
    return (
      providerBookId: review.providerBookId,
      providerTitle: review.providerTitle,
      rows: _rows(review.rows),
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

  wire.ProviderRecoveryDraft _recoveryDraft(
    int bookId,
    String editionKey,
    int start,
    Map<int, int?> choices,
  ) => wire.ProviderRecoveryDraft(
    bookId: bookId,
    editionKey: editionKey,
    start: start,
    choices: [
      for (final entry in choices.entries)
        wire.MigrationChoice(index: entry.key, targetIndex: entry.value),
    ],
  );

  List<MigrationRow> _rows(List<wire.MigrationRow> rows) =>
      List<MigrationRow>.unmodifiable([
        for (final row in rows)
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
      ]);

  static final _session = Random.secure().nextInt(0x7fffffff);
  static int _sequence = 0;

  ProviderOnlineRequest<T> _online<T>(
    String operation,
    Source source,
    bool Function() approved,
    Future<T> Function(
      String db,
      String dir,
      wire.WasmSourceSelection selection,
      String id,
    )
    load,
  ) {
    final selection = wasmSelection(source);
    final id = 'recover.$_session.${++_sequence}';
    var cancelled = false;
    String? pending;
    final result = _run<T>(operation, (db) async {
      final dir = await wasmSourcesDirectory();
      if (cancelled || !approved()) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      pending = dir;
      try {
        return await load(db, dir, selection, id);
      } finally {
        pending = null;
      }
    });
    Future<void> cancel() async {
      if (cancelled) return;
      cancelled = true;
      final dir = pending;
      if (dir == null) return;
      try {
        await api.providerOnlineCancel(
          dir: dir,
          selection: selection,
          operationId: id,
        );
      } catch (_) {
        // The engine also checks the receipt and operation before commit.
      }
    }

    return (result: result, cancel: cancel);
  }

  @override
  ProviderOnlineRequest<ProviderOnlinePlan> previewOnline({
    required Source source,
    required int bookId,
    required String editionKey,
    required int start,
    required Map<int, int?> choices,
    required bool Function() approved,
  }) {
    final draft = _recoveryDraft(bookId, editionKey, start, choices);
    return _online<ProviderOnlinePlan>(
      'providerOnlinePreview',
      source,
      approved,
      (db, dir, selection, id) async {
        final preview = await api.providerOnlinePreview(
          db: db,
          dir: dir,
          selection: selection,
          draft: draft,
          operationId: id,
          consent: true,
        );
        if (preview.rows.length != preview.targetTitles.length ||
            (preview.nextStart != null && preview.nextStart! <= start)) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
        return (
          providerTitle: preview.providerTitle,
          rows: _rows(preview.rows),
          targetTitles: List<String>.unmodifiable(preview.targetTitles),
          targetCount: preview.targetCount,
          matched: preview.matched,
          unmatched: preview.unmatched,
          nextStart: preview.nextStart,
          apply: (List<int> indices, bool Function() confirmed) {
            final chosen = Uint32List.fromList(indices);
            return _online<void>('providerOnlineApply', source, confirmed, (
              db,
              dir,
              selection,
              id,
            ) async {
              final saved = await api.providerOnlineApply(
                db: db,
                dir: dir,
                selection: selection,
                draft: draft,
                operationId: id,
                approval: wire.ProviderOnlineApproval(
                  token: preview.token,
                  indices: chosen,
                  consent: true,
                ),
              );
              if (saved.id != bookId) {
                throw const ProviderLinkFailure(ProviderLinkIssue.stale);
              }
            });
          },
        );
      },
    );
  }
}
