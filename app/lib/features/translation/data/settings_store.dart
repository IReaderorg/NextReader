import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/reading_rules.dart';
import '../domain/translation_service.dart' show TranslationIssue;
import '../domain/translation_settings.dart';
import 'translation_call.dart';

/// Only the widget test bootstrap enables in-memory fixtures. Integration
/// tests use the same native adapter as the installed application.
@visibleForTesting
TranslationRepository? testReadingSettings;

TranslationRepository createReadingSettings(void Function() onChanged) =>
    useTestStores && testReadingSettings != null
    ? testReadingSettings!
    : SettingsStore(onChanged: onChanged);

/// The engine owns the revision, ordering, validation and text transforms.
/// Only non-secret provider preferences are part of this contract.
final class SettingsStore
    implements
        TranslationRepository,
        RuleTools,
        RuleSetPreview,
        RuleChangeReader,
        ReadingRuleSelection,
        TranslationModelCatalog,
        TranslationConnectionTester {
  SettingsStore({String? database, this.onChanged})
    : _location = EngineDatabase(database);

  final EngineDatabase _location;
  final void Function()? onChanged;
  int? _revision;

  @override
  Future<List<TranslationModel>> models({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
  }) => translationCall('models', () async {
    final values = await api.translationModels(
      db: await _location.path,
      provider: provider.name,
      endpoint: endpoint,
      apiKey: translationKey(apiKey),
    );
    return [for (final value in values) TranslationModel(value.id, value.name)];
  });

  @override
  Future<TranslationConnectionCheck> testConnection({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
    String? model,
  }) => translationCall('testConnection', () async {
    final trimmedModel = model?.trim();
    final status = await api.translationTestConnectionV2(
      db: await _location.path,
      provider: provider.name,
      endpoint: endpoint,
      apiKey: translationKey(apiKey),
      model: trimmedModel == null || trimmedModel.isEmpty ? null : trimmedModel,
    );
    return TranslationConnectionCheck(
      ok: status.ok,
      statusCode: status.statusCode,
      latencyMs: status.latencyMs,
      issue: status.issue == null
          ? null
          : TranslationIssue.values.byName(status.issue!.name),
      detail: status.detail,
    );
  });

  Future<T> _run<T>(Future<T> Function(String db) operation) async {
    try {
      return await operation(await _location.path);
    } on RuleFailure {
      rethrow;
    } catch (error, stack) {
      final message = error.toString();
      final issue = message.startsWith('rules.')
          ? RuleIssue.values.asNameMap()[message.substring(6)]
          : null;
      Error.throwWithStackTrace(
        RuleFailure(
          issue ??
              (message == 'rules.server'
                  ? RuleIssue.invalid
                  : RuleIssue.storage),
          error,
        ),
        stack,
      );
    }
  }

  @override
  Future<TranslationSettings> load() => _run((db) async {
    final data = await api.readingPreferences(db: db);
    final server = data.server;
    final tuning = server?.tuning;
    _observe(data.revision);
    return TranslationSettings(
      ReadingRules(data.rules.map(_rule), revision: data.revision),
      server == null
          ? null
          : TranslationServer(
              server.endpoint,
              source: server.source,
              target: server.target,
              provider: TranslationProviderKind.values.byName(server.provider),
              model: server.model,
              prompt: server.prompt,
              tuning: tuning == null
                  ? null
                  : TranslationTuning(
                      contextTokens: tuning.contextTokens,
                      paragraphs: tuning.paragraphs,
                      delayMs: tuning.delayMs,
                      style: TranslationStyle.values.byName(tuning.style),
                      tone: TranslationTone.values.byName(tuning.tone),
                      preserveNovelStyle: tuning.preserveNovelStyle,
                      hideBatchWarning: tuning.hideBatchWarning,
                    ),
            ),
      savedModels: {
        for (final choice in data.savedModels)
          ?TranslationProviderKind.values
              .asNameMap()[choice.provider]: SavedTranslationModel(
            choice.endpoint,
            choice.model,
            contextTokens: choice.contextTokens,
            paragraphs: choice.paragraphs,
          ),
      },
    );
  });

  void _observe(int revision) {
    if (revision > (_revision ?? -1)) _revision = revision;
  }

  TextRule _rule(wire.TextRule row) => TextRule(
    id: row.id,
    kind: RuleKind.values.byName(row.kind.name),
    source: row.source,
    target: row.target,
    enabled: row.enabled,
    matchCase: row.matchCase,
    isRegex: row.isRegex,
    bookId: row.bookId,
    type: TermType.values.byName(row.termType.name),
    note: row.note,
  );

  wire.TextRule _wireRule(TextRule entry) => wire.TextRule(
    id: entry.id,
    kind: wire.RuleKind.values.byName(entry.kind.name),
    source: entry.source,
    target: entry.target,
    enabled: entry.enabled,
    matchCase: entry.matchCase,
    isRegex: entry.isRegex,
    bookId: entry.bookId,
    termType: wire.TermType.values.byName(entry.type.name),
    note: entry.note,
  );

  @override
  Future<List<RuleBook>> booksForRules(
    RuleKind kind, {
    required String query,
    required int offset,
  }) => _run((db) async {
    final books = await api.readingRuleBooks(
      db: db,
      kind: wire.RuleKind.values.byName(kind.name),
      query: query,
      offset: offset,
    );
    return [
      for (final book in books)
        (
          id: book.id,
          title: book.title,
          author: book.author,
          count: book.count,
        ),
    ];
  });

  @override
  Future<List<TextRule>> cleanupPresets() => _run(
    (_) async => (await api.readingCleanupPresets()).map(_rule).toList(),
  );

  @override
  Future<List<RuleChange>> ruleChanges(String before, String after) => _run((
    _,
  ) async {
    final changes = await api.readingRuleChanges(before: before, after: after);
    return [
      for (final change in changes)
        (
          beforeLine: change.beforeLine,
          afterLine: change.afterLine,
          before: change.before,
          after: change.after,
        ),
    ];
  });

  @override
  Future<String> previewRule(TextRule entry, String text) =>
      _run((_) => api.readingRulePreview(entry: _wireRule(entry), text: text));

  @override
  Future<String> previewRuleSet(
    String text, {
    required int? bookId,
    required bool glossary,
    TextRule? draft,
    required int revision,
  }) => _run(
    (db) => api.readingRuleSetPreview(
      db: db,
      text: text,
      bookId: bookId,
      glossary: glossary,
      draft: draft == null ? null : _wireRule(draft),
      revision: revision,
    ),
  );

  Future<void> _edit(
    Future<wire.ReadingPreferences> Function(String) write,
  ) async {
    final result = await _run(write);
    _observe(result.revision);
    onChanged?.call();
  }

  @override
  Future<void> putRule(TextRule entry, {required int revision}) => _edit(
    (db) =>
        api.readingRulePut(db: db, revision: revision, entry: _wireRule(entry)),
  );

  @override
  Future<void> setRulesEnabled(
    List<String> ids, {
    required bool enabled,
    required int revision,
  }) {
    final reviewed = List<String>.unmodifiable(ids);
    return _edit(
      (db) => api.readingRulesSetEnabled(
        db: db,
        ids: reviewed,
        enabled: enabled,
        revision: revision,
      ),
    );
  }

  @override
  Future<void> removeRule(String id, {required int revision}) =>
      _edit((db) => api.readingRuleRemove(db: db, id: id, revision: revision));

  @override
  Future<void> moveRule(String id, int direction, {required int revision}) =>
      _edit(
        (db) => api.readingRuleMove(
          db: db,
          id: id,
          direction: direction,
          revision: revision,
        ),
      );

  Future<int> _expected() async => _revision ?? (await load()).rules.revision;

  @override
  Future<void> setServer(TranslationServer? server) => _edit(
    (db) async => api.readingServerSet(
      db: db,
      revision: await _expected(),
      server: server == null
          ? null
          : wire.ReadingServer(
              endpoint: server.endpoint,
              source: server.source,
              target: server.target,
              provider: server.provider.name,
              model: server.model,
              prompt: server.prompt,
              tuning: switch (server.tuning) {
                null => null,
                final t => wire.TranslationTuning(
                  contextTokens: t.contextTokens,
                  paragraphs: t.paragraphs,
                  delayMs: t.delayMs,
                  style: t.style.name,
                  tone: t.tone.name,
                  preserveNovelStyle: t.preserveNovelStyle,
                  hideBatchWarning: t.hideBatchWarning,
                ),
              },
            ),
    ),
  );

  @override
  Future<void> reset() => _edit(
    (db) async => api.readingReset(
      db: db,
      revision: _revision ?? await api.readingRulesRevision(db: db),
    ),
  );

  @override
  Future<String> prepareText(
    int bookId,
    String text, {
    required bool glossary,
  }) => _run(
    (db) =>
        api.prepareText(db: db, bookId: bookId, text: text, glossary: glossary),
  );
}
