import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

Future<SettingsStore> openRuleStore({
  int books = 1,
  Iterable<TextRule> rules = const [],
  void Function()? onChanged,
}) async {
  final directory = await Directory.systemTemp.createTemp('nextreader-rules-');
  addTearDown(() => directory.delete(recursive: true));
  final path = '${directory.path}/library.db';
  final library = NativeLibrary(database: path);
  addTearDown(library.releaseIdleConnections);
  for (var id = 1; id <= books; id++) {
    final book = await library.saveBook('Volume $id', 'Ada', [
      (title: 'First', text: 'Chapter of volume $id'),
    ]);
    expect(book.id, id);
  }
  final store = SettingsStore(database: path, onChanged: onChanged);
  for (final rule in rules) {
    await store.putRule(rule, revision: (await store.load()).rules.revision);
  }
  return store;
}

/// Stand-in for UI interaction tests. Rule matching and validation are
/// exercised against Rust in the native and HTTP suites.
class TestSettingsStore implements TranslationRepository {
  TestSettingsStore([TranslationSettings? seed])
    : settings = seed ?? TranslationSettings(ReadingRules(const []), null);

  TranslationSettings settings;
  int _id = 0;
  PrepareText? prepare;

  @override
  Future<TranslationSettings> load() async => settings;

  void _save(Iterable<TextRule> rows, int revision) {
    if (settings.rules.revision != revision) {
      throw const RuleFailure(RuleIssue.stale);
    }
    settings = TranslationSettings(
      ReadingRules(rows, revision: revision + 1),
      settings.server,
    );
  }

  @override
  Future<void> putRule(TextRule entry, {required int revision}) async {
    final rows = settings.rules.entries.toList();
    if (entry.id.isEmpty) {
      rows.add(
        TextRule(
          id: 'fixture-${_id++}',
          kind: entry.kind,
          source: entry.source,
          target: entry.target,
          bookId: entry.bookId,
          enabled: entry.enabled,
          isRegex: entry.isRegex,
          matchCase: entry.matchCase,
          type: entry.type,
          note: entry.note,
        ),
      );
    } else {
      final index = rows.indexWhere((e) => e.id == entry.id);
      if (index < 0) throw const RuleFailure(RuleIssue.stale);
      rows[index] = entry;
    }
    _save(rows, revision);
  }

  @override
  Future<void> moveRule(
    String id,
    int direction, {
    required int revision,
  }) async {
    final rows = settings.rules.entries.toList();
    final index = rows.indexWhere((e) => e.id == id);
    final next = index + direction;
    if (index >= 0 && next >= 0 && next < rows.length) {
      rows.insert(next, rows.removeAt(index));
    }
    _save(rows, revision);
  }

  @override
  Future<void> removeRule(String id, {required int revision}) async =>
      _save(settings.rules.entries.where((e) => e.id != id), revision);

  @override
  Future<void> setServer(TranslationServer? server) async =>
      settings = TranslationSettings(settings.rules, server);

  @override
  Future<void> reset() async =>
      settings = TranslationSettings(ReadingRules(const []), null);

  @override
  Future<String> prepareText(
    int bookId,
    String text, {
    required bool glossary,
  }) async {
    final run = prepare;
    return run == null ? text : run(bookId, text, glossary: glossary);
  }
}
