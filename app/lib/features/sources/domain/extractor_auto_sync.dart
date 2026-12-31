import 'registry.dart';
import 'repositories/directory.dart';
import 'source.dart';
import 'wasm_backend.dart';

/// Silently installs or updates every extractor-only provider in [index] so
/// video sources from this repository immediately have all extractors ready.
/// Also retires any superseded extractor IDs listed in `release.replacements`.
Future<int> syncRepositoryExtractors({
  required WasmSourceBackend backend,
  required SourceRegistry registry,
  required WasmRepoIndex index,
  required Uri repository,
  bool Function()? active,
}) async {
  bool stillActive() => active == null || active();
  final repoDeps = collectRepositoryDependencyIds(index.sources);
  var changed = 0;
  final superseded = <String>{};
  for (final candidate in index.current) {
    if (!stillActive()) break;
    if (candidate.cachedOnly || !candidate.installable) continue;
    if (!registry.allows(candidate.requiresAdultAccess)) continue;
    final existing = registry.find(candidate.id);
    final isProvider = isProviderOnlyEntry(
      candidate,
      installedExtractorOnly: existing?.source.extractorOnly ?? false,
      dependencyIds: repoDeps,
    );
    if (!isProvider) continue;
    final alreadyCurrent =
        existing != null &&
        existing.repository == repository &&
        existing.source.version >= candidate.version &&
        (candidate.sha256.isEmpty ||
            existing.source.sha256 == candidate.sha256);
    if (alreadyCurrent) continue;
    try {
      await backend.installFromRepo(
        candidate,
        approvedOrigins: candidate.origins,
        coverOrigins: candidate.coverOrigins,
        repository: repository,
      );
      changed++;
      if (candidate.release case final release?) {
        for (final replaced in release.replacements) {
          if (replaced != candidate.id) superseded.add(replaced);
        }
      }
    } catch (_) {
      // Best-effort: an individual extractor failure never blocks the repo.
    }
  }
  if (superseded.isNotEmpty && stillActive()) {
    for (final oldId in superseded) {
      if (!stillActive()) break;
      final installed = registry.find(oldId);
      if (installed != null &&
          installed.source.extractorOnly &&
          installed.repository == repository) {
        try {
          await registry.remove(oldId);
        } catch (_) {}
      }
    }
  }
  if (changed > 0 && stillActive()) {
    try {
      await registry.load();
    } catch (_) {}
  }
  return changed;
}

/// Coordinates silent periodic extractor updates and on-demand self-healing
/// when a video source fails to resolve playable streams.
final class ExtractorAutoSync {
  ExtractorAutoSync._();

  static const Duration syncInterval = Duration(hours: 6);
  static const Duration healCooldown = Duration(minutes: 15);

  static bool _syncingAll = false;
  static final Map<String, DateTime> _lastHealBySource = <String, DateTime>{};
  static Future<int> Function(String sourceId, {bool Function()? active})?
  _sourceRefresher;
  static Future<int> Function({bool Function()? active})? _allRefresher;

  /// Registers the application-level repository refresher used for zero-stream
  /// self-healing without introducing presentation import cycles.
  static void registerSourceRefresher(
    Future<int> Function(String sourceId, {bool Function()? active}) refresher,
  ) {
    _sourceRefresher = refresher;
  }

  /// Registers an on-demand refresher for all enabled repositories.
  static void registerAllRefresher(
    Future<int> Function({bool Function()? active}) refresher,
  ) {
    _allRefresher = refresher;
  }

  /// True when an application-level bulk extractor refresher is wired.
  static bool get canSyncAll => _allRefresher != null;

  /// Forces an immediate extractor sync across all enabled repositories.
  static Future<int> syncAllNow({bool Function()? active}) async {
    final refresher = _allRefresher;
    if (refresher == null) return 0;
    return refresher(active: active);
  }

  /// Invokes the registered self-healing refresher for [sourceId], if wired.
  static Future<int> healSource(
    String sourceId, {
    bool Function()? active,
  }) async {
    final refresher = _sourceRefresher;
    if (refresher == null) return 0;
    return refresher(sourceId, active: active);
  }

  /// Silently checks enabled repositories for updated extractor-only modules.
  /// Runs at most once per [syncInterval] unless [force] is true.
  static Future<int> syncAll({
    required RepositoryDirectory directory,
    required SourceRegistry registry,
    required WasmSourceBackend backend,
    DateTime? lastSyncedAt,
    Future<void> Function(DateTime timestamp)? onSynced,
    bool Function()? active,
    bool force = false,
  }) async {
    if (_syncingAll) return 0;
    final now = DateTime.now();
    if (!force &&
        lastSyncedAt != null &&
        now.difference(lastSyncedAt) < syncInterval) {
      return 0;
    }
    _syncingAll = true;
    var totalChanged = 0;
    try {
      await registry.load();
      await directory.load();
      final pins = directory.pins
          .where((pin) => pin.enabled && (force || pin.checkedAt != null))
          .toList(growable: false);
      if (pins.isEmpty) return 0;
      for (final pin in pins) {
        if (active?.call() == false) break;
        try {
          final report = await directory.refresh(pin);
          totalChanged += await syncRepositoryExtractors(
            backend: backend,
            registry: registry,
            index: report.index,
            repository: report.pin.url,
            active: active,
          );
        } catch (_) {
          // Offline or unreachable repo: skip cleanly until next window.
        }
      }
      if (active?.call() != false) {
        await onSynced?.call(DateTime.now());
      }
      return totalChanged;
    } catch (_) {
      return totalChanged;
    } finally {
      _syncingAll = false;
    }
  }

  /// Self-heals a video source when all providers return 0 streams by refreshing
  /// its owning repository and installing any newly updated extractors.
  static Future<int> refreshForSource({
    required String sourceId,
    required RepositoryDirectory directory,
    required SourceRegistry registry,
    required WasmSourceBackend backend,
    bool Function()? active,
    bool force = false,
  }) async {
    final now = DateTime.now();
    final last = _lastHealBySource[sourceId];
    if (!force && last != null && now.difference(last) < healCooldown) {
      return 0;
    }
    _lastHealBySource[sourceId] = now;
    try {
      await registry.load();
      final repoUrl = registry.find(sourceId)?.repository;
      if (repoUrl == null) return 0;
      await directory.load();
      final pin = directory.pins
          .where((p) => p.enabled && p.url == repoUrl)
          .firstOrNull;
      if (pin == null) return 0;
      final report = await directory.refresh(pin);
      return await syncRepositoryExtractors(
        backend: backend,
        registry: registry,
        index: report.index,
        repository: report.pin.url,
        active: active,
      );
    } catch (_) {
      return 0;
    }
  }

  /// Clears cooldown state for unit tests.
  static void resetForTesting() {
    _syncingAll = false;
    _lastHealBySource.clear();
  }
}
