import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/design/controls.dart' hide notify;
import 'package:omnira/design/mira.dart';
import 'package:omnira/design/motion.dart' show LoadingSpinner;
import 'package:omnira/design/navigation.dart' show SectionHeader;
import 'package:omnira/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'browse_page.dart';
import 'installed_source_tile.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_health_section.dart' show sourceHealthLabel;
import 'source_install_controls.dart';
import 'source_list_filters.dart';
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
    this.onRepositoryAdded,
    this.onShowAvailable,
  });
  final bool discover;
  final SaveSelection onSave;
  final String searchQuery;
  final int refreshSignal;
  final SourcePinsStore? pinsStore;
  final SourceRegistry? registry;
  final VoidCallback? onRepositoryAdded;
  final VoidCallback? onShowAvailable;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

typedef _InstalledRows = ({
  Record key,
  List<InstalledSource> allEntries,
  bool paused,
  List<Object> rows,
});

class _SourcesPageState extends State<SourcesPage> {
  SourcePinsStore get _pinsStore => widget.pinsStore ?? sourcePins;
  SourceRegistry get _registry => widget.registry ?? sourceRegistry;
  Set<String> _pinned = <String>{};
  SourceListFilters _filters = const SourceListFilters();
  Map<InstalledSource, String?> _health = const {};
  Future<void>? _profileLoad;
  int _request = 0;
  String? _lastUsed;
  late Future<void> _loading = _init();

  @override
  void didUpdateWidget(covariant SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.registry, oldWidget.registry) ||
        !identical(widget.pinsStore, oldWidget.pinsStore)) {
      _profileLoad = null;
      _health = const {};
      _lastUsed = null;
      _pinned = <String>{};
      _loading = _init();
    } else if (widget.refreshSignal != oldWidget.refreshSignal) {
      _loading = _init();
    }
  }

  Future<void> _init({bool retry = false}) async {
    _rows = null;
    final request = ++_request;
    final before = _registry.entries;
    final load = retry ? _registry.reload() : _registry.load();
    await load;
    if (!mounted || request != _request) return;
    // The initial load and an explicit reload by the parent already read
    // profiles. Only a cached load needs a separate local observation.
    if (!retry &&
        identical(before, _registry.entries) &&
        (_profileLoad == null || identical(_profileLoad, load))) {
      unawaited(_refreshHealth(request));
    } else {
      _health = const {};
    }
    _profileLoad = retry ? _registry.load() : load;
    if (identical(_registry, sourceRegistry)) {
      await syncInstalledRepositories();
    }
    if (!mounted || request != _request) return;
    final store = _pinsStore;
    final pinned = await store.loadPinned();
    if (!mounted || request != _request) return;
    final lastUsed = await store.loadLastUsed();
    if (!mounted || request != _request) return;
    _pinned = pinned;
    _lastUsed = lastUsed;
  }

  String? _healthState(InstalledSource item) =>
      _health.containsKey(item) ? _health[item] : item.source.healthState;

  Future<void> _refreshHealth(int request) async {
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) return;
    final session = security?.coverSession;
    final entries = _registry.entries;
    bool current() =>
        mounted &&
        request == _request &&
        identical(entries, _registry.entries) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session;
    try {
      final health = await _registry.readHealth();
      if (current() && health.isNotEmpty) setState(() => _health = health);
    } catch (_) {
      if (!mounted) return;
      if (current() && ModalRoute.of(context)?.isCurrent == true) {
        notify(context, context.l10n.sourceHealthFailed);
      }
    }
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
    final store = _pinsStore;
    try {
      final next = await store.togglePin(item.source.id);
      if (mounted && identical(store, _pinsStore)) {
        setState(() => _pinned = next);
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.sourceHubChangeFailed);
    } finally {
      _writingPins = false;
    }
  }

  bool Function() _activeSession() {
    final registry = _registry;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    return () =>
        mounted &&
        identical(registry, _registry) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        ModalRoute.of(context)?.isCurrent == true;
  }

  Future<void> _install(Uri repository) async {
    final active = _activeSession();
    final registry = _registry;
    final save = widget.onSave;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddSourcePage(
          registry: registry,
          ownerActive: () => mounted && identical(registry, _registry),
          repository: repository,
          onSave: save,
        ),
      ),
    );
    if (mounted && ok == true && active()) {
      notify(context, context.l10n.sourceReportInstalled);
    }
  }

  Future<void> _open(InstalledSource item) async {
    if (!_current(item)) return;
    final source = item.source;
    if (!item.enabled || source.extractorOnly) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    if (ReadingScope.maybeOf(context)?.incognito != true) {
      setState(() => _lastUsed = source.id);
      unawaited(_pinsStore.recordLastUsed(source.id));
    }
    await _visit(
      item,
      (_) => BrowsePage(sources: [source], onSave: widget.onSave),
    );
  }

  Future<void> _visit(InstalledSource item, WidgetBuilder builder) async {
    final active = _activeSession();
    if (!active()) return;
    final request = ++_request;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: builder));
    if (active() &&
        request == _request &&
        identical(_registry.find(item.source.id), item)) {
      await _refreshHealth(request);
    }
  }

  Future<void> _apply(InstalledSource item, SourceRowAction action) =>
      changeInstalledSource(
        context,
        item,
        action,
        registry: _registry,
        active: _activeSession(),
      );

  bool _current(InstalledSource item) {
    if (!mounted ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    if (identical(_registry.find(item.source.id), item)) return true;
    notify(context, context.l10n.sourceRecoveryUnavailable);
    return false;
  }

  Future<void> _manage(InstalledSource item) async {
    if (!_current(item)) return;
    final source = item.source;
    final registry = _registry;
    final active = _activeSession();
    bool current() => active() && _current(item);
    final action = await sheet<String>(
      context,
      sourceAccess(
        registry,
        source.adult,
        (dialog) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: SourceBadge.current(registry, source),
                title: Text(source.name),
                subtitle: Text(
                  [
                    dialog.l10n.sourceInstallSummary(
                      source.base.host,
                      source.language,
                      source.version,
                    ),
                    ?sourceRoleLabel(dialog.l10n, source),
                    ?sourceTypesLabel(dialog.l10n, source.supportedTypes),
                    if (_healthState(item) case final state?)
                      sourceHealthLabel(dialog.l10n, state),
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
    if (!mounted || action == null || !current()) return;
    if (action == 'toggle') {
      return _apply(
        item,
        item.enabled ? SourceRowAction.disable : SourceRowAction.enable,
      );
    }
    if (action == 'browse') return _open(item);
    if (action == 'settings') {
      return _visit(
        item,
        (_) => SourceSettingsPage(source: source, registry: registry),
      );
    }
    if (action == 'report') {
      await showSourceReportSheet(context, item, registry: _registry);
      return;
    }
    if (action == 'refresh' && item.repository != null) {
      return _install(item.repository!);
    }
    if (action == 'remove') await _apply(item, SourceRowAction.remove);
  }

  @override
  Widget build(BuildContext context) => SourceBody(
    child: FutureBuilder<void>(
      future: _loading,
      builder: (context, snapshot) {
        // FutureBuilder retains the last error while a retry is pending.
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: LoadingSpinner.page());
        }
        if (snapshot.hasError) {
          final s = context.l10n;
          return EmptyPanel(
            illustration: const Mira(pose: MiraPose.offline, size: 112),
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
        return StreamBuilder<void>(
          stream: _registry.changes,
          builder: (context, _) => _content(context),
        );
      },
    ),
  );

  // Registry, health and pin snapshots are replaced on change. Retain only
  // the current grouping and build tiles against live state in the viewport.
  _InstalledRows? _rows;

  _InstalledRows _visibleRows(AppStrings s, String query) {
    final discover = widget.discover;
    final key = (
      s,
      _registry.entries,
      discover,
      _health,
      _filters,
      _pinned,
      _lastUsed,
      query,
    );
    final cached = _rows;
    if (cached != null && cached.key == key) return cached;

    // Keep saved pins intact across an upgrade or rollback. The same
    // catalog filter applies to last used, pinned and language sections.
    final allEntries = discover
        ? _registry.entries
              .where((item) => !item.source.extractorOnly)
              .toList(growable: false)
        : _registry.entries;
    final entries = [
      for (final item in allEntries)
        if (_filters.matches(
              item.source.supportedTypes,
              item.source.language,
              item.enabled
                  ? SourceListStatus.enabled
                  : SourceListStatus.disabled,
              healthState: _healthState(item),
            ) &&
            (query.isEmpty ||
                item.source.name.toLowerCase().contains(query) ||
                item.source.id.toLowerCase().contains(query) ||
                item.source.language.toLowerCase().contains(query) ||
                item.source.base.host.toLowerCase().contains(query)))
          item,
    ];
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

    // A viewport lays out the first child of every sliver to estimate its
    // extent. Keep headers and sources in one lazy list, even for many languages.
    final rows = <Object>[
      if (discover && lastUsedEntry != null) ...[
        (s.sourceHubLastUsed, 1),
        lastUsedEntry,
      ],
      if (discover && pinnedEntries.isNotEmpty) ...[
        (s.sourceHubPinned, pinnedEntries.length),
        ...pinnedEntries,
      ],
      for (final lang in langKeys) ...[
        (lang, byLanguage[lang]!.length),
        ...byLanguage[lang]!,
      ],
    ];
    return _rows = (
      key: key,
      allEntries: allEntries,
      paused:
          discover &&
          entries.isNotEmpty &&
          !allEntries.any((item) => item.enabled),
      rows: rows,
    );
  }

  Widget _content(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final discover = widget.discover;
    final query = widget.searchQuery.trim().toLowerCase();
    final data = _visibleRows(s, query);
    final allEntries = data.allEntries;
    final rows = data.rows;
    final filters = SourceFilterButton(
      registry: _registry,
      value: _filters,
      languages: allEntries.map((item) => item.source.language),
      healthStates: allEntries.map(_healthState),
      onChanged: (value) => setState(() => _filters = value),
    );
    final registry = _registry;
    final hub = discover && widget.onShowAvailable != null;
    final add = Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      alignment: WrapAlignment.center,
      children: [
        if (!discover && allEntries.isNotEmpty) filters,
        if (hub && sourceRepositories.pins.any((pin) => pin.enabled))
          FilledButton.icon(
            onPressed: widget.onShowAvailable,
            icon: const Icon(Icons.explore_outlined),
            label: Text(s.sourceHubAvailable),
          )
        else
          ...sourceSetupActions(
            context,
            registry: registry,
            ownerActive: () => mounted && identical(registry, _registry),
            onRepositoryAdded: widget.onRepositoryAdded,
            onSave: widget.onSave,
            includeFile: !hub,
          ),
        if (_registry.showAdult) const AdultAccessButton(),
        if (!hub && (!discover || allEntries.isEmpty))
          OutlinedButton.icon(
            icon: const Icon(Icons.dns_outlined),
            label: Text(s.sourceInstallRepositories),
            onPressed: () => showRepositories(context, onSave: widget.onSave),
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
    Widget sourceRow(InstalledSource item) {
      final source = item.source;
      final browse = discover && item.enabled;
      final health = _healthState(item);
      return InstalledSourceTile(
        name: source.name,
        artwork: SourceBadge.installed(_registry, item),
        role: sourceRoleLabel(s, source),
        types: sourceTypesLabel(s, source.supportedTypes),
        health: health == null ? null : sourceHealthLabel(s, health),
        language: source.language,
        version: source.version,
        adult: source.adult,
        enabled: item.enabled,
        discover: browse,
        isPinned: _pinned.contains(source.id),
        togglePin: () => _togglePin(item),
        setEnabled: (value) => _apply(
          item,
          value ? SourceRowAction.enable : SourceRowAction.disable,
        ),
        onTap: () => browse ? _open(item) : _manage(item),
        onLongPress: () => _manage(item),
        onRemove: () => _apply(item, SourceRowAction.remove),
      );
    }

    return CustomScrollView(
      key: PageStorageKey(('installed', discover)),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          sliver: SliverList.list(
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: discover
                      ? Wrap(
                          spacing: Space.sm,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            filters,
                            if (_registry.showAdult) const AdultAccessButton(),
                          ],
                        )
                      : add,
                ),
              ),
              if (data.paused)
                Text(s.sourceHubPausedHint, style: theme.textTheme.bodyMedium),
              if (rows.isEmpty && (query.isNotEmpty || _filters.active))
                SourceListEmpty(
                  _filters.active
                      ? s.noMatchesFound
                      : s.sourceHubNoMatch(widget.searchQuery.trim()),
                ),
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          sliver: SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final item = rows[i];
              if (item is InstalledSource) return sourceRow(item);
              final (label, count) = item as (String, int);
              return SectionHeader(label, count: count, color: colors.primary);
            },
          ),
        ),
        const SliverPadding(padding: EdgeInsets.only(bottom: Space.section)),
      ],
    );
  }
}
