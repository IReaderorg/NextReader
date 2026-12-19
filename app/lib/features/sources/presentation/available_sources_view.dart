import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'shared.dart';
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
  List<String> _warnings = const [];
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

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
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
      final pins = _directory.pins.where((p) => p.enabled).toList();
      final seen = <String>{};
      final collected = <AvailableSourceItem>[];
      final warnings = <String>[];
      for (final pin in pins) {
        try {
          final report = await _directory.refresh(pin);
          for (final entry in report.index.sources) {
            if (seen.add(entry.id)) {
              collected.add(
                AvailableSourceItem(
                  entry: entry,
                  repository: report.pin,
                  index: report.index,
                ),
              );
            }
          }
        } catch (_) {
          warnings.add(pin.name);
        }
      }
      if (!mounted) return;
      setState(() {
        _items = collected;
        _warnings = warnings;
        _loading = false;
      });
      widget.onCountChanged?.call(
        collected.where((item) => _registry.allows(item.entry.adult)).length,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _directoryFailed = true;
        _loading = false;
      });
    }
  }

  Future<void> _install(AvailableSourceItem item) async {
    final entry = item.entry;
    if (_busyId != null) return;
    if (entry.abi != supportedWasmAbi) {
      notify(
        context,
        context.l10n.sourceInstallAbi(entry.name, entry.abi, supportedWasmAbi),
      );
      return;
    }
    final approved = await confirmSourceInstall(context, entry);
    if (!approved || !mounted) return;
    await _apply([item]);
  }

  Future<void> _updateAll(List<AvailableSourceItem> updates) async {
    if (updates.isEmpty || _busyId != null) return;
    final approved = await confirmSourceUpdates(context, [
      for (final item in updates) item.entry,
    ]);
    if (!approved || !mounted) return;
    await _apply(updates);
  }

  Future<void> _apply(List<AvailableSourceItem> items) async {
    final batch = items.length > 1;
    var updated = 0;
    SourceInstallIssue? issue;
    setState(() => _updateIssue = null);
    try {
      for (final item in items) {
        if (!mounted) break;
        final entry = item.entry;
        // A privacy lock or repository refresh can occur while approval is
        // open, or while another package in this batch is being installed.
        if (!_registry.allows(entry.adult)) {
          issue ??= SourceInstallIssue.locked;
          continue;
        }
        if (!_directory.active(item.repository) ||
            entry.abi != supportedWasmAbi) {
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
      final success = _registry.allows(entry.adult)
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
                _registry.allows(item.entry.adult))
              item,
        ];
        final updates = [
          for (final item in filtered)
            if (installedById[item.entry.id] case final current?
                when item.entry.version > current.source.version)
              item,
        ];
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
          final hasUpdate =
              current != null && entry.version > current.source.version;
          final isInstalled = current != null && !hasUpdate;
          final busy = _busyId == entry.id;
          final monogram = entry.name.trim().isEmpty
              ? '?'
              : entry.name.trim().characters.first.toUpperCase();

          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 4,
              vertical: 2,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            leading: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              alignment: Alignment.center,
              child: Text(
                monogram,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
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
                  const Icon(
                    Icons.check_circle_rounded,
                    size: 16,
                    color: Color(0xFF2E7D32),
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
                : isInstalled
                ? Text(
                    s.installed,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: const Color(0xFF2E7D32),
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
            onTap: _busyId == null && !isInstalled
                ? () => _install(item)
                : null,
          );
        }

        final toolbar = Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: _openAddSource,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(s.sourceInstallAdd),
            ),
            OutlinedButton.icon(
              onPressed: _openRepositories,
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(
                s.sourceInstallRepositoryCount(_directory.pins.length),
              ),
            ),
            IconButton(
              tooltip: s.sourceInstallRefresh,
              onPressed: _loading ? null : _load,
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

        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: toolbar,
              ),
              if (_loading) const LinearProgressIndicator(),
              for (final warning in [
                if (_directoryFailed) s.sourceInstallDirectoryFailed,
                if (_updateIssue case final issue?) issue.label(s),
                for (final name in _warnings) s.sourceInstallWarning(name),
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
                      if (updates.length > 1)
                        TextButton(
                          onPressed: _busyId == null
                              ? () => _updateAll(updates)
                              : null,
                          child: Text(s.sourceInstallUpdateAll(updates.length)),
                        ),
                    ],
                  ),
                ),
                for (final item in updates) row(item),
                const SizedBox(height: Space.sm),
              ],
              if (filtered.isEmpty &&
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
                for (final item in byLanguage[lang]!) row(item),
              ],
            ],
          ),
        );
      },
    );
  }
}
