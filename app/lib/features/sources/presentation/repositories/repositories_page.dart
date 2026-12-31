import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart' hide notify;
import 'package:omnira/design/motion.dart' show LoadingSpinner;
import 'package:omnira/design/theme.dart';

import '../../../../l10n/app_strings.dart';
import '../../../plugins/plugin_scope.dart';
import '../../../plugins/presentation/plugins_page.dart';
import '../../domain/extractor_auto_sync.dart';
import '../../domain/registry.dart';
import '../../domain/repositories/directory.dart';
import '../../domain/repositories/releases.dart';
import '../../domain/repositories/updates.dart';
import '../../domain/source.dart';
import '../shared.dart';
import '../source_install_controls.dart';
import 'actions.dart';
import 'editor.dart';
import 'release_policy.dart';
import 'release_review.dart';

typedef ReviewRepository = Future<bool?> Function(
  BuildContext,
  Uri,
  WasmRepoIndex?,
);

class RepositoriesPage extends StatefulWidget {
  const RepositoriesPage({
    super.key,
    required this.directory,
    required this.registry,
    required this.review,
  });

  final RepositoryDirectory directory;
  final SourceRegistry registry;
  final ReviewRepository review;

  @override
  State<RepositoriesPage> createState() => _RepositoriesPageState();
}

class _RepositoriesPageState extends State<RepositoriesPage> {
  RepositoryDirectory get directory => widget.directory;
  late Future<void> _ready = _load();
  RepositoryPin? _checking;
  bool _syncingExtractors = false;
  RepositoryReport? _report;
  ({RepositoryPin pin, SourceIssue issue})? _failure;

  Future<void> _syncAllExtractors() async {
    if (_syncingExtractors || _checking != null) return;
    setState(() => _syncingExtractors = true);
    try {
      final changed = await ExtractorAutoSync.syncAllNow(
        active: () => mounted,
      );
      if (!mounted) return;
      final s = context.l10n;
      notify(
        context,
        changed > 0 ? s.repositoryInstalled : s.repositoryCurrent,
      );
    } finally {
      if (mounted) setState(() => _syncingExtractors = false);
    }
  }

  Future<void> _load() async {
    await directory.load();
    await widget.registry.load();
  }

  Future<void> _edit([RepositoryPin? pin]) async {
    await editRepository(context, directory, previous: pin);
    if (mounted) setState(_forgetRemoved);
  }

  void _forgetRemoved() {
    if (_report != null && !directory.active(_report!.pin)) _report = null;
    if (_failure != null && !directory.active(_failure!.pin)) _failure = null;
  }

  Future<void> _refresh(RepositoryPin pin) async {
    if (_checking != null) return;
    final previous = _report;
    setState(() {
      _checking = pin;
      _report = null;
      _failure = null;
    });
    try {
      final report = await directory.refresh(pin);
      if (mounted && directory.active(report.pin)) _report = report;
    } catch (error) {
      if (mounted && directory.active(pin)) {
        _failure = (pin: pin, issue: SourceFailure.reason(error));
        if (previous != null && identical(previous.pin, pin)) {
          _report = (pin: pin, index: previous.index.retained());
        }
      }
    } finally {
      if (mounted) setState(() => _checking = null);
    }
  }

  Future<void> _open(RepositoryPin pin, [WasmRepoIndex? index]) async {
    if (!directory.active(pin)) return;
    final result = await widget.review(context, pin.url, index);
    if (mounted) {
      setState(() {
        _forgetRemoved();
        if (_report?.pin == pin && _report?.index.review != null) {
          _report = null;
        }
      });
    }
    if (result == true && mounted) {
      notify(context, context.l10n.repositoryInstalled);
    }
  }

  Future<void> _options(RepositoryPin pin) async {
    final Object store = widget.registry.repository;
    final action = await repositoryActions(
      context,
      pin,
      directory.pins,
      policies: store is RepositoryPolicyStore,
    );
    if (!mounted || action == null || !directory.pins.contains(pin)) return;
    try {
      switch (action) {
        case RepositoryAction.open:
          await _open(pin, _report?.pin == pin ? _report?.index : null);
        case RepositoryAction.policy:
          if (store is RepositoryPolicyStore && !pin.url.hasQuery) {
            final changed = await editReleasePolicy(
              context,
              store: store,
              directory: directory,
              registry: widget.registry,
              url: pin.url,
            );
            if (changed) {
              _report = null;
              _failure = null;
            }
          }
        case RepositoryAction.plugins:
          final controller = PluginScope.controllerOf(context);
          if (controller != null && pin.enabled && !pin.url.hasQuery) {
            await showPluginRepository(
              context,
              controller,
              source: pin.url.toString(),
            );
          }
        case RepositoryAction.edit:
          await _edit(pin);
        case RepositoryAction.toggle:
          await directory.setEnabled(pin, !pin.enabled);
        case RepositoryAction.earlier:
        case RepositoryAction.later:
          final delta = action == RepositoryAction.earlier ? -1 : 1;
          await directory.move(pin, directory.pins.indexOf(pin) + delta);
        case RepositoryAction.remove:
          if (!await confirmRepositoryRemoval(context, pin) || !mounted) {
            return;
          }
          await directory.remove(pin);
      }
      if (mounted) setState(_forgetRemoved);
    } catch (error) {
      if (mounted) notify(context, sourceMessage(context.l10n, error));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _ready,
    builder: (context, snapshot) {
      final s = context.l10n;
      final ready =
          snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError;
      return Scaffold(
        appBar: AppBar(
          title: Text(s.sourceInstallRepositories),
          actions: [
            if (ready &&
                directory.pins.any((p) => p.enabled) &&
                ExtractorAutoSync.canSyncAll)
              IconButton(
                tooltip: s.refresh,
                icon: const Icon(Icons.sync_rounded),
                onPressed: _syncingExtractors || _checking != null
                    ? null
                    : _syncAllExtractors,
              ),
            IconButton(
              tooltip: s.repositoryAdd,
              icon: const Icon(Icons.add_rounded),
              onPressed: ready ? () => _edit() : null,
            ),
          ],
        ),
        body: SourceBody(
          child: snapshot.hasError
              ? SourceMessage(
                  sourceMessage(s, snapshot.error),
                  retry: SourceFailure.reason(snapshot.error).canRetry
                      ? () => setState(() {
                          _ready = _load();
                        })
                      : null,
                )
              : !ready
              ? const Center(child: LoadingSpinner.page())
              : directory.pins.isEmpty
              ? EmptyPanel(
                  icon: Icons.extension_outlined,
                  title: s.sourceInstallEmpty,
                  message: s.repositoryEmptyHint,
                  action: FilledButton.icon(
                    onPressed: () => _edit(),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(s.repositoryAdd),
                  ),
                )
              : StreamBuilder<void>(
                  stream: widget.registry.changes,
                  builder: (context, _) => _list(),
                ),
        ),
      );
    },
  );

  Widget _list() {
    final s = context.l10n;
    final theme = Theme.of(context);
    final report = _report;
    return ListView(
      padding: Space.sheet,
      children: [
        if (_syncingExtractors) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: Space.sm),
        ],
        Text(
          s.repositoryRefreshHint,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: Space.md),
        for (final pin in directory.pins) ...[
          if (pin != directory.pins.first) const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(pin.name),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  pin.url.host,
                  textDirection: TextDirection.ltr,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(_status(pin), style: theme.textTheme.bodySmall),
              ],
            ),
            trailing: pin.enabled
                ? IconButton(
                    tooltip: s.repositoryRefresh(pin.name),
                    icon: const Icon(Icons.sync_rounded),
                    onPressed: _checking == null ? () => _refresh(pin) : null,
                  )
                : const Icon(Icons.pause_circle_outline),
            onTap: _checking == null ? () => _options(pin) : null,
          ),
          if (_checking == pin) const LinearProgressIndicator(),
          if (_failure?.pin == pin)
            SourceInstallError(
              _failure!.issue.label(s),
              retry: _checking == null && _failure!.issue.canRetry
                  ? () => _refresh(pin)
                  : null,
            )
          else if (pin.enabled && pin.partial && _checking != pin)
            SourceInstallError(
              s.sourceInstallPartial(pin.name),
              retry: _checking == null ? () => _refresh(pin) : null,
            ),
          if (report != null && report.pin == pin) ..._results(report),
        ],
      ],
    );
  }

  String _status(RepositoryPin pin) {
    final s = context.l10n;
    if (!pin.enabled) return s.disabled;
    final checked = pin.checkedAt?.toLocal();
    final count = pin.count;
    if (checked == null || count == null) return s.repositoryUnchecked;
    final date = MaterialLocalizations.of(context).formatShortDate(checked);
    final time = TimeOfDay.fromDateTime(checked).format(context);
    return s.repositoryChecked(count, date, time);
  }

  List<Widget> _results(RepositoryReport report) {
    final s = context.l10n;
    final visible = report.index.withSources(
      report.index.sources
          .where((entry) => widget.registry.allows(entry.requiresAdultAccess))
          .toList(growable: false),
    );
    final updates = const FindRepositoryUpdates()(
      report.pin.url,
      visible,
      widget.registry.entries,
    );
    return [
      const SizedBox(height: Space.sm),
      if (report.index.review case final review?) Text(indexSummary(s, review)),
      if (updates.isNotEmpty || !report.index.partial)
        Text(
          updates.isEmpty
              ? s.repositoryCurrent
              : s.repositoryReview(updates.length),
          style: Theme.of(context).textTheme.titleMedium,
        ),
      for (final update in updates)
        ActionTile(
          icon: Icons.upgrade_rounded,
          title: update.installed.source.name,
          subtitle: s.repositoryVersions(
            update.installed.source.version,
            update.entry.version,
          ),
          onTap: () {
            final current = widget.registry.find(update.installed.source.id);
            if (identical(current, update.installed)) {
              _open(report.pin, report.index.withSources([update.entry]));
            } else {
              notify(context, context.l10n.repositoryChanged);
            }
          },
        ),
      const SizedBox(height: Space.md),
      OutlinedButton(
        onPressed: () => _open(report.pin, report.index),
        child: Text(s.repositoryReviewAll),
      ),
      const SizedBox(height: Space.md),
    ];
  }
}
