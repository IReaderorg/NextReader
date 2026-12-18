import '../registry.dart';
import '../source.dart';

typedef RepositoryUpdate = ({InstalledSource installed, WasmRepoEntry entry});

/// Finds newer compatible ABI v1 WASM releases for already-installed sources.
final class FindRepositoryUpdates {
  const FindRepositoryUpdates();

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
    for (final entry in index.sources) {
      final current = pinned[entry.id];
      if (current == null) continue;
      if (entry.abi != supportedWasmAbi ||
          entry.version <= current.source.version ||
          entry.adult != current.source.adult) {
        continue;
      }
      updates.add((installed: current, entry: entry));
    }
    return updates;
  }
}
