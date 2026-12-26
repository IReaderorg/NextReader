import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/repositories/releases.dart';
import '../domain/repositories/updates.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'repositories/release_policy.dart';
import 'repositories/release_review.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_install_controls.dart';

final class AvailableSourceItem {
  const AvailableSourceItem({
    required this.entry,
    required this.repository,
    required this.index,
  });

  final WasmRepoEntry entry;
  final RepositoryPin repository;
  final WasmRepoIndex index;
}

/// IReader-style "Available" tab listing remote `.wasm` sources aggregated from
/// the user's saved repositories, with search, language grouping, update
/// detection, and one-tap install (preserving SHA-256 + origin approval).
/// Zero hardcoded repositories or sources are bundled.
class AvailableSourcesView extends StatefulWidget {
  const AvailableSourcesView({
    super.key,
    this.directory,
    this.registry,
    this.backend,
    this.searchQuery = '',
    this.refreshSignal = 0,
    this.onCountChanged,
  });

  final RepositoryDirectory? directory;
  final SourceRegistry? registry;
  final WasmSourceBackend? backend;
  final String searchQuery;
  final int refreshSignal;
  final ValueChanged<int>? onCountChanged;

  @override
  State<AvailableSourcesView> createState() => _AvailableSourcesViewState();
}

class _AvailableSourcesViewState extends State<AvailableSourcesView> {
  late final RepositoryDirectory _directory =
      widget.directory ?? sourceRepositories;
  late final SourceRegistry _registry = widget.registry ?? sourceRegistry;
  late final WasmSourceBackend _backend = widget.backend ?? wasmBackend;

  List<AvailableSourceItem> _items = const [];
  List<({String name, SourceIssue issue})> _warnings = const [];
  int _generation = 0;
  bool _reviewed = false;
  bool _directoryFailed = false;
  SourceInstallIssue? _updateIssue;
  bool _loading = true;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AvailableSourcesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _load();
    }
  }

  Future<void> _refresh() async {
    if (_loading || _busyId != null) return;
    final pins = _directory.pins.where((pin) => pin.enabled).toList();
    if (pins.isEmpty) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final generation = _generation;
    bool active() =>
        mounted &&
        generation == _generation &&
        security?.sealed != true &&
        security?.coverSession == session;
    final s = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      s.sourceInstallRefresh,
      [
        s.repoReleaseContact,
        for (final pin in pins) [pin.name, pin.url.origin].join(' · '),
      ].join('\n'),
      action: s.refresh,
    );
    if (!confirmed || !active()) return;
    setState(() {
      _loading = true;
      _warnings = const [];
      _updateIssue = null;
      _items = const [];
    });
    final collected = <AvailableSourceItem>[];
    final warnings = <({String name, SourceIssue issue})>[];
    try {
      for (final pin in pins) {
        if (!active()) return;
        if (!_directory.active(pin)) continue;
        try {
          final report = await _directory.refresh(pin);
          if (!active()) return;
          for (final entry in report.index.current) {
            collected.add(
              AvailableSourceItem(
                entry: entry,
                repository: report.pin,
                index: report.index,
              ),
            );
          }
        } catch (error) {
          warnings.add((name: pin.name, issue: SourceFailure.reason(error)));
        }
      }
      if (!active()) return;
      setState(() {
        _items = collected;
        _warnings = warnings;
        _reviewed = true;
      });
      widget.onCountChanged?.call(
        collected
            .where((item) => _registry.allows(item.entry.requiresAdultAccess))
            .length,
      );
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    if (mounted) {
      setState(() {
        _loading = true;
        _items = const [];
        _reviewed = false;
        _warnings = const [];
        _directoryFailed = false;
        _updateIssue = null;
      });
    }
    try {
      await _registry.load();
      if (widget.directory == null) {
        await syncInstalledRepositories();
      } else {
        await _directory.load();
      }
      if (!mounted || generation != _generation) return;
      setState(() => _loading = false);
      widget.onCountChanged?.call(0);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _directoryFailed = true;
        _loading = false;
      });
    }
  }

  Future<void> _policy(AvailableSourceItem item) async {
    final Object store = _backend;
    if (store is! RepositoryPolicyStore ||
        !_directory.active(item.repository)) {
      return;
    }
    final changed = await editReleasePolicy(
      context,
      store: store,
      directory: _directory,
      registry: _registry,
      url: item.repository.url,
      entry: item.entry,
    );
    if (changed && mounted) await _load();
  }

  Future<void> _install(
    AvailableSourceItem item, {
    bool canInstall = true,
  }) async {
    final entry = item.entry;
    if (_busyId != null || _loading || !_directory.active(item.repository)) {
      return;
    }
    if (!_registry.allows(entry.requiresAdultAccess)) return;
    if (entry.abi != supportedWasmAbi && entry.release == null) {
      notify(
        context,
        context.l10n.sourceInstallAbi(entry.name, entry.abi, supportedWasmAbi),
      );
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final generation = _generation;
    final before = _registry.find(entry.id);
    bool active() =>
        mounted &&
        generation == _generation &&
        security?.sealed != true &&
        security?.coverSession == session &&
        _registry.allows(entry.requiresAdultAccess) &&
        identical(before, _registry.find(entry.id));
    final approved = await confirmSourceInstall(
      context,
      entry,
      registry: _registry,
      backend: _backend,
      canInstall: canInstall,
      settings: _backend is RepositoryPolicyStore ? () => _policy(item) : null,
    );
    if (!approved || !active()) return;
    await _apply([item], active);
  }

  Future<void> _updateAll(List<AvailableSourceItem> updates) async {
    if (updates.isEmpty || _busyId != null) return;
    // Applying one set can change the installed members of another set.
    // Each set needs a fresh review against the resulting registry.
    if (updates.any((item) => item.entry.dependencyPlan.isNotEmpty)) return;
    final generation = _generation;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final previous = {
      for (final item in updates) item.entry: _registry.find(item.entry.id),
    };
    bool active() =>
        mounted &&
        generation == _generation &&
        security?.sealed != true &&
        security?.coverSession == session &&
        previous.entries.every((e) {
          // A lock hides a legacy entry already reviewed in the batch.
          // _apply skips it while locked. If visible again it must still
          // match the reviewed installation, like every other update.
          if (e.key.release == null &&
              !_registry.allows(e.key.requiresAdultAccess)) {
            return true;
          }
          return identical(e.value, _registry.find(e.key.id));
        });
    final legacy = [
      for (final item in updates)
        if (item.entry.release == null) item.entry,
    ];
    if (legacy.isNotEmpty && !await confirmSourceUpdates(context, legacy)) {
      return;
    }
    for (final item in updates) {
      if (!mounted || !active()) return;
      if (item.entry.release == null) continue;
      final approved = await confirmSourceInstall(
        context,
        item.entry,
        registry: _registry,
        backend: _backend,
      );
      if (!approved) return;
    }
    if (active()) await _apply(updates, active);
  }

  Future<void> _apply(
    List<AvailableSourceItem> items,
    bool Function() active,
  ) async {
    final batch = items.length > 1;
    var updated = 0;
    SourceInstallIssue? issue;
    setState(() => _updateIssue = null);
    try {
      for (final item in items) {
        if (!active()) {
          issue ??= SourceInstallIssue.changed;
          break;
        }
        final entry = item.entry;
        // A privacy lock or repository refresh can occur while approval is
        // open, or while another package in this batch is being installed.
        if (!_registry.allows(entry.requiresAdultAccess)) {
          issue ??= SourceInstallIssue.locked;
          continue;
        }
        if (!_directory.active(item.repository) || !entry.installable) {
          issue ??= SourceInstallIssue.changed;
          continue;
        }
        setState(() => _busyId = entry.id);
        try {
          await _backend.installFromRepo(
            entry,
            approvedOrigins: entry.origins,
            coverOrigins: entry.coverOrigins,
            repository: item.repository.url,
          );
          updated++;
        } catch (error) {
          final failure = SourceInstallIssue.from(error);
          if (issue == null || failure == SourceInstallIssue.mismatch) {
            issue = failure;
          }
        }
      }
      if (updated > 0) {
        try {
          await _registry.reload();
        } catch (_) {
          issue = SourceInstallIssue.reload;
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyId = null;
          _updateIssue = batch ? issue : null;
        });
      }
    }
    if (!mounted) return;
    final s = context.l10n;
    if (batch) {
      notify(context, s.sourceInstallUpdated(updated, items.length));
    } else {
      final entry = items.single.entry;
      final success = _registry.allows(entry.requiresAdultAccess)
          ? s.sourceInstallSuccess(entry.name)
          : s.sourceReportInstalled;
      notify(context, issue?.label(s) ?? success);
    }
  }

  Future<void> _openAddSource() async {
    final ok = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => const AddSourcePage()));
    if (!mounted) return;
    if (ok == true) notify(context, context.l10n.sourceReportInstalled);
    await _load();
  }

  Future<void> _openRepositories() async {
    await showRepositories(context);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = context.l10n;
    final colors = theme.colorScheme;
    final query = widget.searchQuery.trim().toLowerCase();

    return StreamBuilder<void>(
      stream: _registry.changes,
      builder: (context, _) {
        final installedById = {
          for (final item in _registry.entries) item.source.id: item,
        };
        final filtered = [
          for (final item in _items)
            if ((query.isEmpty ||
                    item.entry.name.toLowerCase().contains(query) ||
                    item.entry.language.toLowerCase().contains(query) ||
                    item.entry.id.toLowerCase().contains(query)) &&
                _registry.allows(item.entry.requiresAdultAccess))
              item,
        ];
        final updates = [
          for (final item in filtered)
            if (FindRepositoryUpdates.eligible(
              item.repository.url,
              item.entry,
              installedById[item.entry.id],
            ))
              item,
        ];
        final separate = updates.any(
          (item) => item.entry.dependencyPlan.isNotEmpty,
        );
        final byLanguage = <String, List<AvailableSourceItem>>{};
        for (final item in filtered) {
          byLanguage
              .putIfAbsent(
                s.sourceInstallLanguage(item.entry.language),
                () => [],
              )
              .add(item);
        }
        final langKeys = byLanguage.keys.toList()..sort();

        Widget row(AvailableSourceItem item) {
          final entry = item.entry;
          final current = installedById[entry.id];
          final hasUpdate = FindRepositoryUpdates.eligible(
            item.repository.url,
            entry,
            current,
          );
          final isInstalled =
              current != null &&
              current.repository == item.repository.url &&
              !hasUpdate;
          final role =
              current != null &&
                  isInstalled &&
                  entry.sha256.isNotEmpty &&
                  current.source.sha256 == entry.sha256
              ? sourceRoleLabel(s, current.source)
              : null;
          final otherRepository =
              current != null && current.repository != item.repository.url;
          final reviewOnly =
              entry.release != null &&
              (isInstalled || otherRepository || !entry.installable);
          final busy = _busyId == entry.id;
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 4,
              vertical: 2,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            leading: SourceBadge.repository(
              _registry,
              _backend,
              item.repository.url,
              entry,
              active: () => !_loading && _directory.active(item.repository),
            ),
            title: Row(
              children: [
                Flexible(
                  child: Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isInstalled) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.check_circle_rounded,
                    size: 16,
                    color: colors.primary,
                  ),
                ],
              ],
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(item.repository.name, style: theme.textTheme.labelSmall),
                  if (role != null)
                    Text(role, style: theme.textTheme.labelSmall),
                  if (entry.release case final release?)
                    Text(
                      releaseSummary(s, release),
                      style: theme.textTheme.labelSmall,
                    ),
                  Text(
                    entry.language.toUpperCase(),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    s.sourceInstallVersion(entry.version),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      child: Text(
                        s.sourceInstallWasm,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            trailing: busy
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : reviewOnly
                ? IconButton(
                    tooltip: s.repoReleasePackage,
                    icon: const Icon(Icons.info_outline_rounded),
                    onPressed: _busyId == null
                        ? () => _install(item, canInstall: false)
                        : null,
                  )
                : otherRepository
                ? null
                : isInstalled
                ? Text(
                    s.installed,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : FilledButton.tonal(
                    onPressed: _busyId == null ? () => _install(item) : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: Text(hasUpdate ? s.update : s.install),
                  ),
            onTap:
                _busyId == null &&
                    ((!isInstalled && !otherRepository) || reviewOnly)
                ? () => _install(item, canInstall: !reviewOnly)
                : null,
          );
        }

        final toolbar = Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: _loading || _busyId != null ? null : _openAddSource,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(s.sourceInstallAdd),
            ),
            OutlinedButton.icon(
              onPressed: _loading || _busyId != null ? null : _openRepositories,
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(
                s.sourceInstallRepositoryCount(_directory.pins.length),
              ),
            ),
            IconButton(
              tooltip: s.sourceInstallRefresh,
              onPressed:
                  _loading ||
                      _busyId != null ||
                      !_directoryFailed &&
                          !_directory.pins.any((pin) => pin.enabled)
                  ? null
                  : _directoryFailed
                  ? _load
                  : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        );

        if (_loading && _items.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }

        if (_directory.pins.isEmpty && !_directoryFailed) {
          return EmptyPanel(
            title: s.sourceInstallEmpty,
            message: s.sourceInstallEmptyHelp,
            icon: Icons.extension_outlined,
            action: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _openAddSource,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(s.sourceInstallAdd),
                ),
                OutlinedButton.icon(
                  onPressed: _openRepositories,
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(s.sourceInstallRepositories),
                ),
              ],
            ),
          );
        }

        final rows = <Object>[
          Padding(padding: const EdgeInsets.only(bottom: 10), child: toolbar),
          if (_loading) const LinearProgressIndicator(),
          for (final warning in [
            if (_directoryFailed) s.sourceInstallDirectoryFailed,
            if (_updateIssue case final issue?) issue.label(s),
            for (final warning in _warnings)
              [
                s.sourceInstallWarning(warning.name),
                warning.issue.label(s),
              ].join('\n'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: Space.sm),
              child: Card(
                color: colors.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    warning,
                    style: TextStyle(color: colors.onErrorContainer),
                  ),
                ),
              ),
            ),
          if (updates.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      s.sourceInstallUpdates,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (updates.length > 1 && !separate)
                    TextButton(
                      onPressed: _busyId == null
                          ? () => _updateAll(updates)
                          : null,
                      child: Text(s.sourceInstallUpdateAll(updates.length)),
                    ),
                ],
              ),
            ),
            if (updates.length > 1 && separate)
              Text(
                s.sourceDependencyIndividual,
                style: theme.textTheme.bodySmall,
              ),
            ...updates,
            const SizedBox(height: Space.sm),
          ],
          if (!_reviewed && !_directoryFailed && !_loading) ...[
            Text(s.repositoryRefreshHint),
            for (final pin in _directory.pins)
              ListTile(
                leading: Icon(
                  pin.enabled ? Icons.dns_outlined : Icons.pause_circle_outline,
                ),
                title: Text(pin.name),
                subtitle: Text(pin.enabled ? pin.url.origin : s.disabled),
                onTap: _openRepositories,
              ),
          ],
          if (_reviewed &&
              filtered.isEmpty &&
              !_loading &&
              !_directoryFailed &&
              _warnings.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xl),
              child: Center(
                child: Text(
                  query.isEmpty
                      ? s.sourceInstallNoSources
                      : s.sourceInstallNoMatches(widget.searchQuery.trim()),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          for (final lang in langKeys) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
              child: Text(
                lang,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ...byLanguage[lang]!,
          ],
        ];
        return RefreshIndicator(
          onRefresh: _directoryFailed ? _load : _refresh,
          child: ListView.builder(
            key: const PageStorageKey('available-sources'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, Space.section),
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final item = rows[i];
              return item is AvailableSourceItem ? row(item) : item as Widget;
            },
          ),
        );
      },
    );
  }
}
