import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/translation_service.dart';
import '../device_translation.dart';
import 'translation_call.dart';

@visibleForTesting
TranslationService? testTranslationService;

final _engine = EngineTranslationService();

TranslationService get translationService =>
    useTestStores && testTranslationService != null
    ? testTranslationService!
    : _engine;

/// The same typed calls serve native Flutter and the local web server.
final class EngineTranslationService
    implements
        TranslationService,
        ReviewedTranslationQueue,
        CatalogTranslator,
        SubtitleTranslator,
        FollowingTranslation {
  EngineTranslationService({String? database})
    : _location = EngineDatabase(database);

  final EngineDatabase _location;

  @override
  Future<String> approveCatalog({
    required int revision,
    required bool titles,
    required bool descriptions,
    required String apiKey,
  }) => translationCall(
    'catalogApprove',
    () async => api.translationCatalogApprove(
      db: await _location.path,
      revision: revision,
      titles: titles,
      descriptions: descriptions,
      apiKey: translationKey(apiKey),
    ),
  );

  @override
  Future<List<String>> translateCatalog(
    String token,
    List<String> texts, {
    required bool description,
  }) => translationCall(
    'catalogText',
    () async => api.translationCatalogText(
      db: await _location.path,
      token: token,
      texts: texts,
      description: description,
    ),
  );

  @override
  Future<void> revokeCatalog(String token) => translationCall(
    'catalogRevoke',
    () async =>
        api.translationCatalogRevoke(db: await _location.path, token: token),
  );

  @override
  Future<String> approveSubtitles({
    required int revision,
    required String apiKey,
    required bool consent,
  }) => translationCall(
    'subtitleApprove',
    () async => api.translationSubtitleApprove(
      db: await _location.path,
      revision: revision,
      apiKey: translationKey(apiKey),
      consent: consent,
    ),
  );

  @override
  Future<List<String>> translateSubtitles(String token, List<String> texts) =>
      translationCall(
        'subtitleText',
        () async => api.translationSubtitleText(
          db: await _location.path,
          token: token,
          texts: texts,
        ),
      );

  @override
  Future<void> revokeSubtitles(String token) => translationCall(
    'subtitleRevoke',
    () async =>
        api.translationSubtitleRevoke(db: await _location.path, token: token),
  );

  TranslationSnapshot _map(wire.TranslationState state) => TranslationSnapshot(
    paused: state.paused,
    submitted: List.unmodifiable(state.submitted),
    tasks: List.unmodifiable(
      state.tasks.map(
        (task) => TranslationTask(
          id: task.id,
          bookId: task.bookId,
          chapterIndex: task.chapterIndex,
          title: task.title,
          status: TranslationTaskStatus.values.byName(task.status.name),
          done: task.done,
          total: task.total,
          foreground: task.foreground,
          saved: task.saved,
          useGlossary: task.useGlossary,
          revision: task.revision,
          issue: task.issue == null
              ? null
              : TranslationIssue.values.byName(task.issue!.name),
          httpStatus: task.httpStatus,
          detail: task.detail,
        ),
      ),
    ),
  );

  @override
  Future<NextTranslation?> reviewNext({
    required int bookId,
    required int chapterIndex,
    required int revision,
  }) => translationCall('reviewNext', () async {
    final planned = await api.translationReviewNext(
      db: await _location.path,
      bookId: bookId,
      chapterIndex: chapterIndex,
      revision: revision,
    );
    return planned == null
        ? null
        : (
            chapterIndex: planned.chapterIndex,
            title: planned.title,
            identity: planned.identity,
          );
  });

  @override
  Future<void> enqueueNext({
    required TranslationTask foreground,
    required NextTranslation approvedChapter,
    required String apiKey,
    required bool Function() stillApproved,
  }) => translationCall('enqueueNext', () async {
    final path = await _location.path;
    if (!stillApproved()) {
      throw const TranslationFailure(TranslationIssue.stale);
    }
    final state = await api.translationEnqueueNext(
      db: path,
      foregroundJob: foreground.id,
      identity: approvedChapter.identity,
      request: wire.TranslationRequest(
        bookId: foreground.bookId,
        chapterIndices: Uint32List.fromList([approvedChapter.chapterIndex]),
        text: null,
        useGlossary: foreground.useGlossary,
        revision: foreground.revision,
        approved: true,
        apiKey: translationKey(apiKey),
      ),
    );
    if (state.submitted.length != 1) {
      throw const TranslationFailure(TranslationIssue.unavailable);
    }
  });

  @override
  Future<TranslationSnapshot> submit({
    required int bookId,
    required List<int> chapterIndices,
    required int revision,
    required bool useGlossary,
    required String apiKey,
    String? text,
  }) => translationCall(
    'start',
    () async => _map(
      await api.translationStart(
        db: await _location.path,
        request: wire.TranslationRequest(
          bookId: bookId,
          chapterIndices: Uint32List.fromList(chapterIndices),
          text: text,
          useGlossary: useGlossary,
          revision: revision,
          approved: true,
          apiKey: translationKey(apiKey),
        ),
      ),
    ),
  );

  @override
  Future<TranslationSnapshot> state() => translationCall(
    'state',
    () async => _map(await api.translationState(db: await _location.path)),
  );

  @override
  Future<TranslationSnapshot> clearReviewed(List<TranslationTask> tasks) =>
      translationCall('clearReviewed', () async {
        final reviewed = [
          for (final task in tasks)
            wire.TranslationTaskRecord(
              id: task.id,
              bookId: task.bookId,
              chapterIndex: task.chapterIndex,
              title: task.title,
              status: wire.TranslationTaskStatus.values.byName(
                task.status.name,
              ),
              done: task.done,
              total: task.total,
              foreground: task.foreground,
              saved: task.saved,
              useGlossary: task.useGlossary,
              revision: task.revision,
              issue: task.issue == null
                  ? null
                  : wire.TranslationIssue.values.byName(task.issue!.name),
            ),
        ];
        return _map(
          await api.translationClearReviewed(
            db: await _location.path,
            tasks: reviewed,
          ),
        );
      });

  @override
  Future<TranslationSnapshot> control(
    TranslationAction action, {
    String? id,
    String? apiKey,
  }) => translationCall(action.name, () async {
    if (action == TranslationAction.resume ||
        action == TranslationAction.retry) {
      await DeviceTranslation.bindWorker();
    }
    return _map(
      await api.translationControl(
        db: await _location.path,
        action: wire.TranslationAction.values.byName(action.name),
        id: id,
        apiKey: apiKey == null ? null : translationKey(apiKey),
      ),
    );
  });

  @override
  Future<String> result(String id) => translationCall(
    'result',
    () async => api.translationResult(db: await _location.path, id: id),
  );

  @override
  Future<List<int>> bilingualColumns(String original, String translated) =>
      translationCall('bilingualColumns', () async {
        await ensureEngine();
        final bounds = await api.translationBilingualColumns(
          original: original,
          translated: translated,
        );
        if (bounds.length % 4 != 0 || bounds.length > 65536 * 4) {
          throw const TranslationFailure(TranslationIssue.unavailable);
        }
        return bounds;
      });

  @override
  Future<String> bilingual(String original, String translated) =>
      translationCall('bilingual', () async {
        await ensureEngine();
        return api.translationBilingual(
          original: original,
          translated: translated,
        );
      });
}
