import 'package:material_ui/material_ui.dart';

import 'data/repositories/preferences.dart';
import 'domain/extractor_auto_sync.dart';
import 'domain/repositories/directory.dart';
import 'domain/repositories/releases.dart';
import 'domain/source.dart' show SaveSelection;
import 'domain/wasm_backend.dart' show CachedRepositoryReader;
import 'presentation/add_source_page.dart';
import 'presentation/repositories/repositories_page.dart';
import 'source_services.dart';

const _preferences = RepositoryPreferences();
final _directory = RepositoryDirectory(
  _preferences,
  fetchIndex: wasmBackend.fetchRepositoryIndex,
  fetchCachedIndex: switch (wasmBackend) {
    final CachedRepositoryReader reader => reader.fetchRepositoryIndexCached,
    _ => null,
  },
  onForget: (url) async {
    final Object backend = wasmBackend;
    if (backend is RepositoryPolicyStore) await backend.forgetRepository(url);
    try {
      await sourceRegistry.load();
      final orphans = sourceRegistry.entries
          .where(
            (item) => item.source.extractorOnly && item.repository == url,
          )
          .toList(growable: false);
      for (final item in orphans) {
        try {
          await sourceRegistry.remove(item.source.id);
        } catch (_) {}
      }
    } catch (_) {}
  },
);

RepositoryDirectory get sourceRepositories => _directory;

bool _extractorRefresherWired = false;

void _ensureExtractorRefresher() {
  if (_extractorRefresherWired) return;
  _extractorRefresherWired = true;
  ExtractorAutoSync.registerSourceRefresher(refreshExtractorsForSource);
  ExtractorAutoSync.registerAllRefresher(
    ({bool Function()? active}) =>
        syncExtractorsIfDue(active: active, force: true),
  );
}

/// Silently updates installed extractor-only providers across enabled
/// repositories at most once every 6 hours (or immediately when [force] is true).
Future<int> syncExtractorsIfDue({
  bool Function()? active,
  bool force = false,
}) async {
  _ensureExtractorRefresher();
  try {
    final last = await _preferences.lastExtractorSync();
    return await ExtractorAutoSync.syncAll(
      directory: _directory,
      registry: sourceRegistry,
      backend: wasmBackend,
      lastSyncedAt: last,
      active: active,
      force: force,
      onSynced: _preferences.saveLastExtractorSync,
    );
  } catch (_) {
    return 0;
  }
}

/// Self-heals a video source when all providers return 0 streams by refreshing
/// its owning repository and installing any newly updated extractors.
Future<int> refreshExtractorsForSource(
  String sourceId, {
  bool Function()? active,
}) => ExtractorAutoSync.refreshForSource(
  sourceId: sourceId,
  directory: _directory,
  registry: sourceRegistry,
  backend: wasmBackend,
  active: active,
);

/// Ensures a repository URL used to install a source is persisted in the user's
/// saved repository list so it survives restarts.
Future<void> rememberSourceRepository(Uri url, {String? name}) async {
  try {
    await _directory.load();
    final canonical = url.toString();
    if (_directory.pins.any((pin) => pin.url.toString() == canonical)) return;
    final label = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : url.host;
    await _directory.save(label, canonical);
  } catch (_) {
    // Do not block source installation if repository pinning fails.
  }
}

/// Recovers repository pins from installed WASM sources whose `repository_url`
/// was saved in `registry.json` before server-side preference persistence.
Future<void> syncInstalledRepositories() async {
  try {
    await sourceRegistry.load();
    await _directory.load();
    if (await _preferences.hasSavedList()) return;
    final existing = {for (final pin in _directory.pins) pin.url.toString()};
    for (final entry in sourceRegistry.entries) {
      final repo = entry.repository;
      if (repo == null) continue;
      final canonical = repo.toString();
      if (existing.add(canonical)) {
        await _directory.save(repo.host, canonical);
      }
    }
  } catch (_) {
    // Best-effort sync; keep existing sources visible.
  }
}

Future<void> showRepositories(
  BuildContext context, {
  SaveSelection? onSave,
}) async {
  await syncInstalledRepositories();
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => RepositoriesPage(
        directory: _directory,
        registry: sourceRegistry,
        review: (context, url, index) => Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => AddSourcePage(
              repository: url,
              initialIndex: index,
              onSave: onSave,
            ),
          ),
        ),
      ),
    ),
  );
}
