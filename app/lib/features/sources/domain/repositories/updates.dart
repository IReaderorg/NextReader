import '../registry.dart';
import '../source.dart';

typedef RepositoryUpdate = ({InstalledSource installed, WasmRepoEntry entry});

/// Finds newer compatible ABI v1 WASM releases for already-installed sources.
final class FindRepositoryUpdates {
  const FindRepositoryUpdates();

  static bool eligible(
    Uri repository,
    WasmRepoEntry entry,
    InstalledSource? installed,
  ) =>
      installed != null &&
      installed.repository == repository &&
      installed.source.id == entry.id &&
      installed.source.adult == entry.adult &&
      entry.release?.previous != true &&
      entry.installable &&
      entry.version > installed.source.version;

  List<RepositoryUpdate> call(
    Uri repository,
    WasmRepoIndex index,
    List<InstalledSource> installed,
  ) {
    final pinned = {
      for (final item in installed)
        if (item.repository == repository) item.source.id: item,
    };
    final updates = <RepositoryUpdate>[];
    for (final entry in index.current) {
      final current = pinned[entry.id];
      if (current == null) continue;
      if (!eligible(repository, entry, current)) continue;
      updates.add((installed: current, entry: entry));
    }
    return updates;
  }
}
