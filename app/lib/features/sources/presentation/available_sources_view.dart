import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'shared.dart';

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

  static String _languageLabel(String code) => switch (code.toLowerCase()) {
    'en' => 'English',
    'fa' => 'Persian',
    'ja' => 'Japanese',
    'zh' || 'zh-cn' || 'zh-tw' => 'Chinese',
    'ko' => 'Korean',
    'es' => 'Spanish',
    'fr' => 'French',
    'de' => 'German',
    'ru' => 'Russian',
    'pt' || 'pt-br' => 'Portuguese',
    'ar' => 'Arabic',
    'tr' => 'Turkish',
    'id' => 'Indonesian',
    'vi' => 'Vietnamese',
    'all' || 'multi' => 'Multi-language',
    _ => code.toUpperCase(),
  };

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _warnings = const [];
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
        } catch (error) {
          warnings.add('${pin.name}: ${message(error)}');
        }
      }
      if (!mounted) return;
      setState(() {
        _items = collected;
        _warnings = warnings;
        _loading = false;
      });
      widget.onCountChanged?.call(collected.length);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _warnings = [message(error)];
        _loading = false;
      });
    }
  }

  Future<void> _install(AvailableSourceItem item) async {
    final entry = item.entry;
    if (entry.abi != supportedWasmAbi) {
      notify(
        context,
        '${entry.name} requires ABI ${entry.abi} (this app supports ABI $supportedWasmAbi).',
      );
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Install ${entry.name}?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Version ${entry.version} · ${entry.language.toUpperCase()} · ABI ${entry.abi}',
              ),
              const SizedBox(height: Space.sm),
              const Text('Approved website origins:'),
              Text(entry.origins.join('\n')),
              if (entry.coverOrigins.isNotEmpty) ...[
                const SizedBox(height: Space.sm),
                const Text('Approved cover CDN origins:'),
                Text(entry.coverOrigins.join('\n')),
              ],
              const SizedBox(height: Space.sm),
              Text('SHA-256: ${entry.sha256}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Approve & Install'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() => _busyId = entry.id);
    try {
      await _backend.installFromRepo(
        entry,
        approvedOrigins: entry.origins,
        coverOrigins: entry.coverOrigins,
        repository: item.repository.url,
      );
      await _registry.reload();
      if (mounted) notify(context, '${entry.name} installed');
    } catch (error) {
      if (mounted) notify(context, message(error));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _updateAll(List<AvailableSourceItem> updates) async {
    if (updates.isEmpty || _busyId != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Update ${updates.length} source(s)?'),
        content: Text(
          'Install latest verified WASM packages for: ${updates.map((u) => u.entry.name).join(', ')}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Approve & Update all'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    var updatedCount = 0;
    for (final item in updates) {
      if (!mounted) return;
      if (item.entry.abi != supportedWasmAbi) continue;
      setState(() => _busyId = item.entry.id);
      try {
        await _backend.installFromRepo(
          item.entry,
          approvedOrigins: item.entry.origins,
          coverOrigins: item.entry.coverOrigins,
          repository: item.repository.url,
        );
        updatedCount++;
      } catch (_) {
        // Continue remaining updates even if one fails.
      }
    }
    await _registry.reload();
    if (mounted) {
      setState(() => _busyId = null);
      notify(context, 'Updated $updatedCount source(s).');
    }
  }

  Future<void> _openAddSource() async {
    final ok = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => const AddSourcePage()));
    if (!mounted) return;
    if (ok == true) notify(context, 'Source installed');
    await _load();
  }

  Future<void> _openRepositories() async {
    await showRepositories(context);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                (!item.entry.adult || _registry.showAdult))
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
              .putIfAbsent(_languageLabel(item.entry.language), () => [])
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
              : entry.name.trim().substring(0, 1).toUpperCase();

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
                    'v${entry.version}',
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
                        'WASM',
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
                    'Installed',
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
                    child: Text(hasUpdate ? 'Update' : 'Install'),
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
              label: const Text('Add source'),
            ),
            OutlinedButton.icon(
              onPressed: _openRepositories,
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text('Repositories (${_directory.pins.length})'),
            ),
            IconButton(
              tooltip: 'Refresh repositories',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        );

        if (_loading && _items.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }

        if (_directory.pins.isEmpty) {
          return EmptyPanel(
            title: 'No repositories added yet',
            message: 'Add an external HTTPS repository URL or install a local .wasm file to see available sources here.',
            icon: Icons.extension_outlined,
            action: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _openAddSource,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add source'),
                ),
                OutlinedButton.icon(
                  onPressed: _openRepositories,
                  icon: const Icon(Icons.dns_outlined),
                  label: const Text('Repositories'),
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
              for (final warning in _warnings)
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
                          'Updates available',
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
                          child: Text('Update all (${updates.length})'),
                        ),
                    ],
                  ),
                ),
                for (final item in updates) row(item),
                const SizedBox(height: Space.sm),
              ],
              if (filtered.isEmpty && !_loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xl),
                  child: Center(
                    child: Text(
                      query.isEmpty
                          ? 'No sources found in your enabled repositories.'
                          : 'No available sources match “$query”.',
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
