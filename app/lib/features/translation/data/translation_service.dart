import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/translation_service.dart';

@visibleForTesting
TranslationService? testTranslationService;

final _engine = EngineTranslationService();

TranslationService get translationService =>
    useTestStores && testTranslationService != null
    ? testTranslationService!
    : _engine;

/// The same typed calls serve native Flutter and the local web server.
final class EngineTranslationService implements TranslationService {
  EngineTranslationService({String? database})
    : _location = EngineDatabase(database);

  final EngineDatabase _location;

  Future<T> _run<T>(String operation, Future<T> Function() call) async {
    try {
      return await call();
    } catch (error, stack) {
      final code = error.toString();
      const prefix = 'translation.';
      final issue = code.startsWith(prefix)
          ? TranslationIssue.values.asNameMap()[code.substring(prefix.length)]
          : null;
      Error.throwWithStackTrace(
        TranslationFailure(
          issue ?? TranslationIssue.unavailable,
          error,
          operation,
        ),
        stack,
      );
    }
  }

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
        ),
      ),
    ),
  );

  @override
  Future<TranslationSnapshot> submit({
    required int bookId,
    required List<int> chapterIndices,
    required int revision,
    required bool useGlossary,
    required String apiKey,
    String? text,
  }) => _run(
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
          apiKey: apiKey,
        ),
      ),
    ),
  );

  @override
  Future<TranslationSnapshot> state() => _run(
    'state',
    () async => _map(await api.translationState(db: await _location.path)),
  );

  @override
  Future<TranslationSnapshot> control(
    TranslationAction action, {
    String? id,
    String? apiKey,
  }) => _run(
    action.name,
    () async => _map(
      await api.translationControl(
        db: await _location.path,
        action: wire.TranslationAction.values.byName(action.name),
        id: id,
        apiKey: apiKey,
      ),
    ),
  );

  @override
  Future<String> result(String id) => _run(
    'result',
    () async => api.translationResult(db: await _location.path, id: id),
  );

  @override
  Future<String> bilingual(String original, String translated) =>
      _run('bilingual', () async {
        await ensureEngine();
        return api.translationBilingual(
          original: original,
          translated: translated,
        );
      });
}
