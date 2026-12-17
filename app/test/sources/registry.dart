import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'fixtures.dart';

class MemoryStore implements SourceRepository {
  List<InstalledSource> entries = [];
  bool fail = false;
  @override
  Future<List<InstalledSource>> load() async => entries;
  @override
  Future<void> save(List<InstalledSource> updated) async {
    if (fail) throw const SourceFailure('Disk full');
    entries = updated;
  }
}

Future<void> main() async {
  final store = MemoryStore();
  final registry = SourceRegistry(store);
  final source = decodeSources(sourceJson).sources.single;
  await registry.load();
  await registry.install([source], null);
  await registry.enable(source.id, false);
  final restarted = SourceRegistry(store);
  await restarted.load();
  if (restarted.entries.single.enabled) throw StateError('ignored disabled');
  store.fail = true;
  try {
    await restarted.remove(source.id);
    throw StateError('missed failure');
  } on SourceFailure {
    if (restarted.entries.single.source.id != source.id) {
      throw StateError('lost on failure');
    }
  }
  store.fail = false;
  final changed = decodeSources(
    sourceJson.replaceAll('novels.example.org', 'spoof.example.org'),
  ).sources.single;
  try {
    await restarted.install([changed], null);
    throw StateError('allowed origin change');
  } on SourceFailure {
    await restarted.remove(source.id);
  }
  if (store.entries.isNotEmpty) throw StateError('missed removal');
}
