import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'browse_page.dart';
import 'installed_source_tile.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_report_sheet.dart';
import 'source_settings_page.dart';

export 'browse_page.dart' show showSourceSearch;

class SourcesPage extends StatefulWidget {
  const SourcesPage({
    super.key,
    required this.discover,
    required this.onSave,
    this.searchQuery = '',
    this.refreshSignal = 0,
    this.pinsStore,
    this.registry,
  });
  final bool discover;
  final SaveSelection onSave;
  final String searchQuery;
  final int refreshSignal;
  final SourcePinsStore? pinsStore;
  final SourceRegistry? registry;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  late final SourcePinsStore _pinsStore = widget.pinsStore ?? sourcePins;
  late final SourceRegistry _registry = widget.registry ?? sourceRegistry;
  Set<String> _pinned = <String>{};
  String? _lastUsed;
  late Future<void> _loading = _init();

  @override
  void didUpdateWidget(covariant SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshSignal != oldWidget.refreshSignal) _loading = _init();
  }

  Future<void> _init({bool retry = false}) async {
    if (retry) {
      await _registry.reload();
    } else {
      await _registry.load();
    }
    if (!mounted) return;
    if (identical(_registry, sourceRegistry)) {
      await syncInstalledRepositories();
    }
    if (!mounted) return;
    final pinned = await _pinsStore.loadPinned();
    final lastUsed = await _pinsStore.loadLastUsed();
    if (!mounted) return;
    _pinned = pinned;
    _lastUsed = lastUsed;
  }

  bool _writingPins = false;

  Future<void> _togglePin(InstalledSource item) async {
    if (_writingPins ||
        !item.enabled ||
        item.source.extractorOnly ||
        !_current(item)) {
      return;
    }
    _writingPins = true;
    try {
      final next = await _pinsStore.togglePin(item.source.id);
      if (mounted) setState(() => _pinned = next);
    } catch (_) {
      if (mounted) notify(context, context.l10n.sourceHubChangeFailed);
    } finally {
      _writingPins = false;
    }
  }

  Future<void> _install([Uri? repository]) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => AddSourcePage(repository: repository)),
    );
    if (mounted && ok == true) {
      notify(context, context.l10n.sourceReportInstalled);
    }
  }

  void _open(Source source) {
    final item = _registry.find(source.id);
    if (item == null ||
        !item.enabled ||
        source.extractorOnly ||
        !identical(item.source, source)) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    setState(() => _lastUsed = source.id);
    _pinsStore.recordLastUsed(source.id);
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage(sources: [source], onSave: widget.onSave),
      ),
    );
  }

  Future<void> _apply(Future<void> change, {bool removing = false}) async {
    try {
      await change;
    } catch (error) {
      if (!mounted) return;
      final s = context.l10n;
      notify(
        context,
        SourceFailure.reason(error) == SourceIssue.dependencyConflict
            ? s.sourceRecoveryDependencyConflict
            : removing
            ? s.sourceHubRemoveFailed
            : s.sourceHubChangeFailed,
      );
    }
  }

  bool _current(InstalledSource item) {
    if (identical(_registry.find(item.source.id), item)) return true;
    notify(context, context.l10n.sourceRecoveryUnavailable);
    return false;
  }

  Future<void> _manage(InstalledSource item) async {
    final source = item.source;
    final action = await sheet<String>(
      context,
      sourceAccess(
        _registry,
        source.adult,
        (dialog) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: SourceBadge.current(_registry, source),
                title: Text(source.name),
                subtitle: Text(
                  [
                    dialog.l10n.sourceInstallSummary(
                      source.base.host,
                      source.language,
                      source.version,
                    ),
                    ?sourceRoleLabel(dialog.l10n, source),
                  ].join('\n'),
                ),
              ),
              if (source.sha256.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.verified_user_outlined),
                  title: Text(dialog.l10n.sourceHubApproved),
                  subtitle: Text(
                    dialog.l10n.sourceHubApprovalDetails(
                      source.effectiveOrigins.join('\n'),
                      source.sha256.substring(
                        0,
                        source.sha256.length >= 16 ? 16 : source.sha256.length,
                      ),
                    ),
                  ),
                ),
              if (item.enabled && !source.extractorOnly)
                ActionTile(
                  icon: Icons.explore_outlined,
                  title: dialog.l10n.browse,
                  onTap: () => Navigator.pop(dialog, 'browse'),
                ),
              if (widget.discover)
                ActionTile(
                  icon: item.enabled
                      ? Icons.pause_circle_outline_rounded
                      : Icons.play_circle_outline_rounded,
                  title: item.enabled
                      ? dialog.l10n.sourceHubDisable(source.name)
                      : dialog.l10n.sourceHubEnable(source.name),
                  onTap: () => Navigator.pop(dialog, 'toggle'),
                ),
              ActionTile(
                icon: Icons.tune_rounded,
                title: dialog.l10n.sourceReportSettings,
                subtitle: dialog.l10n.sourceHubSettingsHint,
                onTap: () => Navigator.pop(dialog, 'settings'),
              ),
              ActionTile(
                icon: Icons.assignment_outlined,
                title: dialog.l10n.sourceReportRecoveryTitle,
                subtitle: dialog.l10n.sourceReportRecoveryHint,
                onTap: () => Navigator.pop(dialog, 'report'),
              ),
              if (item.repository != null)
                ActionTile(
                  icon: Icons.sync_rounded,
                  title: dialog.l10n.sourceHubCheck,
                  subtitle: item.repository!.host,
                  onTap: () => Navigator.pop(dialog, 'refresh'),
                ),
              ActionTile(
                icon: Icons.delete_outline_rounded,
                title: dialog.l10n.sourceHubRemove,
                subtitle: dialog.l10n.sourceHubRemoveHint,
                onTap: () => Navigator.pop(dialog, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null || !_current(item)) return;
    if (action == 'toggle') {
      return _apply(_registry.enable(source.id, !item.enabled));
    }
    if (action == 'browse') _open(source);
    if (action == 'settings') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) =>
              SourceSettingsPage(source: source, registry: _registry),
        ),
      );
      return;
    }
    if (action == 'report') {
      await showSourceReportSheet(context, item, registry: _registry);
      return;
    }
    if (action == 'refresh') return _install(item.repository);
    if (action == 'remove') {
      final s = context.l10n;
      final accepted = await confirmReaderAction(
        context,
        s.sourceHubRemoveTitle(source.name),
        s.sourceHubRemoveDetail,
      );
      if (!mounted || !accepted || !_current(item)) return;
      await _apply(_registry.remove(source.id), removing: true);
    }
  }

  @override
  Widget build(BuildContext context) => SourceBody(
    child: FutureBuilder<void>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          final s = context.l10n;
          return EmptyPanel(
            icon: Icons.cloud_off_outlined,
            title: s.sources,
            message: s.sourceHubLoadFailed,
            action: TextButton(
              onPressed: () => setState(() {
                _loading = _init(retry: true);
              }),
              child: Text(s.tryAgain),
            ),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        return StreamBuilder<void>(
          stream: _registry.changes,
          builder: (context, _) => _content(context),
        );
      },
    ),
  );

  Widget _content(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final discover = widget.discover;
    final query = widget.searchQuery.trim().toLowerCase();
    // Keep saved pins intact across an upgrade or rollback. The same
    // catalog filter applies to last used, pinned and language sections.
    final allEntries = discover
        ? _registry.entries.where((item) => !item.source.extractorOnly)
        : _registry.entries;
    final entries = [
      for (final item in allEntries)
        if (query.isEmpty ||
            item.source.name.toLowerCase().contains(query) ||
            item.source.id.toLowerCase().contains(query) ||
            item.source.language.toLowerCase().contains(query) ||
            item.source.base.host.toLowerCase().contains(query))
          item,
    ];
    final addSource = FilledButton.icon(
      onPressed: () => _install(),
      icon: const Icon(Icons.add_rounded),
      label: Text(s.sourceInstallAdd),
    );
    final add = Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      alignment: WrapAlignment.center,
      children: [
        addSource,
        if (_registry.showAdult) const AdultAccessButton(),
        if (!discover)
          OutlinedButton.icon(
            icon: const Icon(Icons.dns_outlined),
            label: Text(s.sourceInstallRepositories),
            onPressed: () => showRepositories(context),
          ),
      ],
    );
    if (allEntries.isEmpty) {
      return EmptyPanel(
        title: discover ? s.sourceHubDiscover : s.sourceHubFirst,
        message: s.sourceHubEmptyHint,
        action: add,
        icon: discover ? Icons.explore_outlined : Icons.extension_outlined,
      );
    }
    final colors = theme.colorScheme;
    final lastUsedEntry = _lastUsed == null
        ? null
        : entries
              .where((e) => e.enabled && e.source.id == _lastUsed)
              .cast<InstalledSource?>()
              .firstOrNull;
    final pinnedEntries = [
      for (final e in entries)
        if (e.enabled && _pinned.contains(e.source.id)) e,
    ];
    final byLanguage = <String, List<InstalledSource>>{};
    for (final e in entries) {
      final group = s.sourceInstallLanguage(e.source.language);
      byLanguage.putIfAbsent(group, () => []).add(e);
    }
    final langKeys = byLanguage.keys.toList()..sort();

    Widget sourceRow(InstalledSource item) {
      final source = item.source;
      final browse = discover && item.enabled;
      return InstalledSourceTile(
        name: source.name,
        artwork: SourceBadge.installed(_registry, item),
        role: sourceRoleLabel(s, source),
        language: source.language,
        version: source.version,
        adult: source.adult,
        enabled: item.enabled,
        discover: browse,
        isPinned: _pinned.contains(source.id),
        togglePin: () => _togglePin(item),
        setEnabled: (value) => _apply(_registry.enable(source.id, value)),
        onTap: () => browse ? _open(source) : _manage(item),
        onLongPress: () => _manage(item),
      );
    }

    Widget group(String label, List<InstalledSource> rows) =>
        SliverList.builder(
          itemCount: rows.length + 1,
          itemBuilder: (_, i) {
            if (i > 0) return sourceRow(rows[i - 1]);
            return Semantics(
              header: true,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(0, 10, 0, 6),
                child: Text(
                  label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          },
        );
    return CustomScrollView(
      key: PageStorageKey(('installed', discover)),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          sliver: SliverList.list(
            children: [
              if (!discover ||
                  _registry.showAdult ||
                  (entries.isNotEmpty &&
                      !allEntries.any((item) => item.enabled)))
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.sm),
                  child: discover
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_registry.showAdult) const AdultAccessButton(),
                            if (entries.isNotEmpty &&
                                !allEntries.any((item) => item.enabled))
                              Text(
                                s.sourceHubPausedHint,
                                style: theme.textTheme.bodyMedium,
                              ),
                          ],
                        )
                      : Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: add,
                        ),
                ),
              if (entries.isEmpty && query.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xl),
                  child: Center(
                    child: Text(
                      s.sourceHubNoMatch(widget.searchQuery.trim()),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        for (final section in [
          if (discover && lastUsedEntry != null)
            group(s.sourceHubLastUsed, [lastUsedEntry]),
          if (discover && pinnedEntries.isNotEmpty)
            group(s.sourceHubPinned, pinnedEntries),
          for (final lang in langKeys) group(lang, byLanguage[lang]!),
        ])
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            sliver: section,
          ),
        const SliverPadding(padding: EdgeInsets.only(bottom: Space.section)),
      ],
    );
  }
}
