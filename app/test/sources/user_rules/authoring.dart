import 'dart:convert';

import 'package:nextreader/features/sources/data/rule_documents.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/author_sources.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../fixtures.dart' show sourceJson;
import '../registry.dart' show MemoryStore;
import 'compatibility.dart' show example, check;
import 'management.dart' show refused;

Future<void> main() async {
  final registry = SourceRegistry(MemoryStore());
  final editor = AuthorSources(registry, const RuleDocuments());
  final uuid = decodeSources(sourceJson).sources.single;
  await registry.install([uuid], null);
  final existing = registry.userSources.single;
  final draft = editor.open(existing);
  check(draft[RuleInput.sourceName] == 'Online shelf', 'title in editor');
  check(draft[RuleInput.searchUrl].contains('{{key}}'), 'IReader placeholder');
  draft[RuleInput.sourceName] = '  Edited  ';
  draft.enabled = false;
  await editor.save(draft);
  final changed = registry.userSources.single;
  check(
    changed.source.id == 'shelf' &&
        changed.source.version == 1 &&
        !changed.enabled,
    'original binding retained',
  );
  check(changed.source.name == 'Edited', 'saved');
  await refused(editor.save(draft));
  final fresh = editor.open();
  check(fresh[RuleInput.language] == 'en' && fresh.enabled, 'IReader defaults');
  check(
    fresh.missing.contains(RuleInput.sourceName) &&
        fresh.missing.contains(RuleInput.content),
    'required validation',
  );
  await refused(editor.save(fresh));
  final loaded = editor.import(jsonEncode(example));
  check(
    loaded.missing.isEmpty && loaded.reverse && !loaded.enabled,
    'all fields imported',
  );
  check(loaded[RuleInput.searchTitle] == '.name@text', 'selector mapping');
  loaded[RuleInput.searchTitle] = '.hit@text';
  final json = editor.export(loaded);
  check(
    json.contains('.hit@text') && registry.userSources.length == 1,
    'review before saving',
  );
  await editor.save(loaded);
  final all = decodeSources(editor.exportAll()).sources;
  check(
    all.length == 2 && all.last.search!.title == '.hit',
    'all source export',
  );
  try {
    editor.import(editor.exportAll());
    throw StateError('multiple definitions silently conflated');
  } on SourceFailure {
    return;
  }
}
