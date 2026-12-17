import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'extension_fixtures.dart';
import 'fixtures.dart';
import 'registry.dart' show MemoryStore;

final flagged = decodeSources(
  bundleIndexEntry.replaceFirst('"nsfw":false', '"nsfw":true'),
).extensions.single;
final repository = Uri.parse('https://index.example.org/index.json');
final marked = Source.scripted(
  flagged,
  ScriptIdentity(
    sha256: 'a' * 64,
    size: 160,
    url: flagged.scriptUrl(repository),
    origins: ['https://content.example.org'],
  ),
  repository: repository,
);

void check(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}

Future<void> main() async {
  final store = MemoryStore();
  final registry = SourceRegistry(store);
  final plain = decodeSources(sourceJson).sources.single;
  final batch = (sources: [plain, marked], extensions: [flagged], rejected: 0);
  await registry.load();
  final visible = registry.visible(batch);
  check(
    visible.extensions.isEmpty && visible.sources.single == plain,
    'initial preview',
  );
  bool denied = false;
  try {
    await registry.install([marked], repository);
  } on SourceFailure {
    denied = true;
  }
  check(denied && store.entries.isEmpty, 'default must refuse grants');
  await registry.setShowAdult(true);
  check(
    registry.visible(batch).extensions.single == flagged,
    'enabled preview',
  );
  await registry.install([marked], repository);
  var entry = registry.find(marked.id)!;
  registry.restrictAdult(true);
  check(
    registry.showAdult &&
        registry.entries.isEmpty &&
        registry.visible(batch).extensions.isEmpty,
    'locked without changing preferences',
  );
  denied = false;
  try {
    await registry.install([marked], repository);
  } on SourceFailure {
    denied = true;
  }
  check(
    denied && registry.scriptDigests.contains(marked.script!.sha256),
    'locked blocks activation and preserves file',
  );
  registry.restrictAdult(false);
  check(
    !identical(entry, registry.find(marked.id)),
    'new grant invalidates in-flight work',
  );
  entry = registry.find(marked.id)!;
  await registry.setShowAdult(false);
  check(
    registry.entries.isEmpty && registry.find(marked.id) == null,
    'hidden and inaccessible',
  );
  await registry.install([plain], null);
  await registry.enable(plain.id, false);
  check(
    registry.scriptDigests.contains(marked.script!.sha256),
    'protect hidden script files during collection',
  );
  check(
    store.entries.length == 2,
    'preserve hidden sources during unrelated writes',
  );
  await registry.setShowAdult(true);
  check(
    registry.find(marked.id)!.enabled &&
        !identical(entry, registry.find(marked.id)),
    'discard late requests',
  );
  check(!registry.find(plain.id)!.enabled, 'preserve individual controls');
}
