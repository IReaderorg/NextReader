import 'dart:convert';

import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/user_source.dart';

import '../registry.dart' show MemoryStore;
import '../fixtures.dart' show sourceJson;
import 'compatibility.dart' show example, check;

Future<void> refused(Future<void> change) async {
  try {
    await change;
  } on SourceFailure {
    return;
  }
  throw StateError('unexpected write');
}

Future<void> main() async {
  final repository = MemoryStore();
  final registry = SourceRegistry(repository);
  final local = decodeSources(jsonEncode(example)).sources.single as UserSource;
  final other = decodeSources(sourceJson).sources.single as UserSource;
  final origin = Uri.parse('https://example.org/index');
  await registry.install([other], origin);
  await registry.saveUserSource(local);
  final entry = registry.userSources.single;
  check(!entry.enabled && entry.source == local, 'create');
  await refused(registry.saveUserSource(local));
  await refused(
    registry.saveUserSource(other, replacing: registry.find(other.id)),
  );
  await refused(registry.saveUserSource(other, replacing: entry));
  await registry.enable(local.id, true);
  await refused(registry.saveUserSource(local, replacing: entry));
  final changed =
      decodeSources(
            jsonEncode({
              ...example,
              'bookSourceName': 'Updated',
              'enabled': true,
            }),
          ).sources.single
          as UserSource;
  final latest = registry.userSources.single;
  repository.fail = true;
  await refused(registry.saveUserSource(changed, replacing: latest));
  check(
    registry.userSources.single == latest,
    'failed write retains prior rules',
  );
  repository.fail = false;
  await registry.saveUserSource(changed, replacing: latest);
  check(registry.userSources.single.source.name == 'Updated', 'edited');
  await refused(registry.removeUserSources([latest]));
  final selected = registry.userSources;
  repository.fail = true;
  await refused(registry.removeUserSources(selected));
  check(registry.userSources.single.source == changed, 'failed delete');
  repository.fail = false;
  await registry.removeUserSources(selected);
  check(
    registry.userSources.isEmpty &&
        registry.entries.single.repository == origin,
    'remove only local rules',
  );
}
