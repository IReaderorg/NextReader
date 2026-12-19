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
import 'shared.dart';
import 'source_report_sheet.dart';
import 'source_settings_page.dart';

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
    if (widget.registry == null) {
      await syncInstalledRepositories();
    }
    if (!mounted) return;
    final pinned = await _pinsStore.loadPinned();
    final lastUsed = await _pinsStore.loadLastUsed();
    if (!mounted) return;
    _pinned = pinned;
    _lastUsed = lastUsed;
  }

  Future<void> _togglePin(String sourceId) async {
    final next = await _pinsStore.togglePin(sourceId);
    if (mounted) setState(() => _pinned = next);
  }

  Future<void> _install([Uri? repository]) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => AddSourcePage(repository: repository)),
    );
    if (mounted && ok == true) {
      notify(context, context.l10n.sourceReportInstalled);
    }
  }

  void _open(List<Source> sources) {
    if (sources.length == 1) {
      final id = sources.first.id;
      setState(() => _lastUsed = id);
      _pinsStore.recordLastUsed(id);
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage(sources: sources, onSave: widget.onSave),
      ),
    );
  }

  Future<void> _apply(Future<void> change, {bool removing = false}) async {
    try {
      await change;
    } catch (_) {
      if (!mounted) return;
      final s = context.l10n;
      notify(
        context,
        removing ? s.sourceHubRemoveFailed : s.sourceHubChangeFailed,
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
                title: Text(source.name),
                subtitle: Text(
                  dialog.l10n.sourceInstallSummary(
                    source.base.host,
                    source.language,
                    source.version,
                  ),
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
              if (item.enabled)
                ActionTile(
                  icon: Icons.explore_outlined,
                  title: dialog.l10n.browse,
                  onTap: () => Navigator.pop(dialog, 'browse'),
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
    if (action == 'browse') _open([source]);
    if (action == 'settings') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => SourceSettingsPage(source: source)),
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
    final allEntries = _registry.entries
        .where((item) => !discover || item.enabled)
        .toList();
    final entries = [
      for (final item in allEntries)
        if (query.isEmpty ||
            item.source.name.toLowerCase().contains(query) ||
            item.source.language.toLowerCase().contains(query) ||
            item.source.base.host.toLowerCase().contains(query))
          item,
    ];
    final searchable = [
      for (final e in allEntries)
        if (e.source.canSearch) e.source,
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
      final disabled = discover && _registry.entries.isNotEmpty;
      return EmptyPanel(
        title: disabled
            ? s.sourceHubPaused
            : discover
            ? s.sourceHubDiscover
            : s.sourceHubFirst,
        message: disabled ? s.sourceHubPausedHint : s.sourceHubEmptyHint,
        action: add,
        icon: discover ? Icons.explore_outlined : Icons.extension_outlined,
      );
    }
    final colors = theme.colorScheme;
    final lastUsedEntry = _lastUsed == null
        ? null
        : entries
              .where((e) => e.source.id == _lastUsed)
              .cast<InstalledSource?>()
              .firstOrNull;
    final pinnedEntries = [
      for (final e in entries)
        if (_pinned.contains(e.source.id)) e,
    ];
    final byLanguage = <String, List<InstalledSource>>{};
    for (final e in entries) {
      final group = s.sourceInstallLanguage(e.source.language);
      byLanguage.putIfAbsent(group, () => []).add(e);
    }
    final langKeys = byLanguage.keys.toList()..sort();

    Widget sourceRow(InstalledSource item) {
      final source = item.source;
      final isPinned = _pinned.contains(source.id);
      final monogram = source.name.trim().isEmpty
          ? '?'
          : source.name.trim().characters.first.toUpperCase();
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: ExcludeSemantics(
            child: Text(
              monogram,
              style: theme.textTheme.titleMedium?.copyWith(
                color: colors.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                source.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (item.enabled) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.check_circle_rounded,
                semanticLabel: s.sourceHubEnabled,
                size: 16,
                color: const Color(0xFF2E7D32),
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
                source.language.toUpperCase(),
                semanticsLabel: s.sourceInstallLanguage(source.language),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                s.sourceInstallVersion(source.version),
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
              if (source.adult)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.errorContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    child: Text(
                      s.sourceHubAdult,
                      semanticsLabel: s.adultContentWarning,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onErrorContainer,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        trailing: discover
            ? IconButton(
                tooltip: isPinned ? s.sourceHubUnpin : s.sourceHubPin,
                icon: Icon(
                  isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  color: isPinned ? colors.primary : colors.onSurfaceVariant,
                ),
                onPressed: () => _togglePin(source.id),
              )
            : Semantics(
                label: item.enabled
                    ? s.sourceHubDisable(source.name)
                    : s.sourceHubEnable(source.name),
                child: Switch(
                  value: item.enabled,
                  onChanged: (value) =>
                      _apply(_registry.enable(source.id, value)),
                ),
              ),
        onTap: () => discover ? _open([source]) : _manage(item),
        onLongPress: () => _manage(item),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: discover
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_registry.showAdult) const AdultAccessButton(),
                    if (searchable.length > 1)
                      OutlinedButton.icon(
                        onPressed: () => _open(searchable),
                        icon: const Icon(Icons.search_rounded),
                        label: Text(s.sourceHubSearchAll),
                      ),
                  ],
                )
              : Align(alignment: AlignmentDirectional.centerStart, child: add),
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
        if (discover && lastUsedEntry != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
            child: Text(
              s.sourceHubLastUsed,
              style: theme.textTheme.labelLarge?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          sourceRow(lastUsedEntry),
          const SizedBox(height: Space.sm),
        ],
        if (discover && pinnedEntries.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
            child: Text(
              s.sourceHubPinned,
              style: theme.textTheme.labelLarge?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final item in pinnedEntries) sourceRow(item),
          const SizedBox(height: Space.sm),
        ],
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
          for (final item in byLanguage[lang]!) sourceRow(item),
        ],
      ],
    );
  }
}
