import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/project_links.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_diagnostics.dart';
import '../domain/wasm_backend.dart';
import '../source_services.dart';
import 'shared.dart' show SourceIssueLabel, sourceAccess, sourceRoleLabel;
import 'source_access.dart';
import 'source_badge.dart';
import 'source_health_section.dart';
import 'source_install_controls.dart';
import 'source_settings_page.dart';

/// The engine supplies only fields suitable for export. The installed source
/// contains private display and installation data and must stay out of here.
String _reportText(AppStrings s, SourceDiagnostics report) => [
  s.sourceReportHeading,
  s.sourceReportId(report.id),
  s.sourceReportVersion(report.version),
  s.sourceReportLanguage(report.language),
  s.sourceReportStatus(report.enabled ? s.enabled : s.disabled),
  s.sourceReportBase(report.baseOrigin ?? s.sourceReportOmitted),
  s.sourceReportRepository(
    report.localInstall
        ? s.sourceReportLocal
        : report.repositoryOrigin ?? s.sourceReportOmitted,
  ),
  for (final origin in report.approvedOrigins) s.sourceReportApproved(origin),
  for (final origin in report.coverOrigins) s.sourceReportCover(origin),
  if (report.sha256.isNotEmpty) s.sourceReportFingerprint(report.sha256),
].join('\n');

Future<void> showSourceReportSheet(
  BuildContext context,
  InstalledSource item, {
  SourceDiagnosticsReader? reader,
  SourceRegistry? registry,
}) {
  final owner = registry ?? sourceRegistry;
  final Object repository = owner.repository;
  return sheet<void>(
    context,
    sourceAccess(
      owner,
      item.source.adult,
      (_) => _SourceReportSheet(
        item: item,
        registry: owner,
        backend: repository is WasmSourceBackend ? repository : null,
        reader:
            reader ??
            (repository is SourceDiagnosticsReader ? repository : null),
      ),
    ),
  );
}

class _SourceReportSheet extends StatefulWidget {
  const _SourceReportSheet({
    required this.item,
    required this.registry,
    required this.backend,
    required this.reader,
  });

  final InstalledSource item;
  final SourceRegistry registry;
  final WasmSourceBackend? backend;
  final SourceDiagnosticsReader? reader;

  @override
  State<_SourceReportSheet> createState() => _SourceReportSheetState();
}

enum _Notice {
  changed,
  copied,
  copyFailed,
  fetching,
  unlisted,
  installed,
  restored,
  restoredSet,
  setUnverified,
  unavailable,
  unverified,
  recoveryFailed;

  String label(AppStrings s) => switch (this) {
    changed => s.sourceReportChanged,
    copied => s.sourceReportCopied,
    copyFailed => s.copyFailed,
    fetching => s.sourceReportFetching,
    unlisted => s.sourceReportUnlisted,
    installed => s.sourceReportInstalled,
    restored => s.sourceRollbackDone,
    restoredSet => s.sourceRecoverySetDone,
    setUnverified => s.sourceRecoverySetUnverified,
    unavailable => s.sourceRecoveryUnavailable,
    unverified => s.sourceRecoveryUnverified,
    recoveryFailed => s.sourceReportRecoveryFailed,
  };
}

typedef _Previous = ({SourceRollbackCandidate? review, SourceIssue? issue});

class _SourceReportSheetState extends State<_SourceReportSheet> {
  SourceDiagnostics? _report;
  _Notice? _notice;
  SourceIssue? _sourceIssue;
  late InstalledSource _reviewed;
  Future<_Previous>? _previous;
  bool _busy = false;

  String get _id => widget.item.source.id;
  InstalledSource get _item => widget.registry.find(_id) ?? widget.item;
  bool get _active =>
      ModalRoute.of(context)?.isCurrent == true &&
      widget.registry.allows(_item.source.adult);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<SourceDiagnostics?> _read() async {
    try {
      final result = await widget.reader?.sourceDiagnostics(_id);
      return result?.id == _id ? result : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _busy = true;
      _report = null;
      _notice = null;
      _sourceIssue = null;
      _loadPrevious();
    });
    final updated = await _read();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _report = updated;
    });
  }

  void _loadPrevious() {
    _reviewed = _item;
    // Set recovery inspects multiple binaries. Defer that work until a
    // reader requests a review, even for newly installed members.
    _previous = widget.registry.repository is SourceRollbackSet
        ? null
        : _readPrevious(_reviewed);
  }

  Future<_Previous> _readPrevious(InstalledSource current) async {
    try {
      final review = await widget.registry.previousVersion(current);
      return (review: review, issue: null);
    } catch (error) {
      return (review: null, issue: SourceFailure.reason(error));
    }
  }

  Future<void> _restore([SourceRollbackCandidate? known]) async {
    final before = _reviewed;
    final registry = widget.registry;
    final snapshot = registry.entries;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    final private = reading?.incognito;
    var restricted = before.source.adult;
    bool visible() =>
        mounted &&
        route?.isActive == true &&
        identical(
          security,
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        ) &&
        identical(
          reading,
          context.getInheritedWidgetOfExactType<ReadingScope>()?.notifier,
        ) &&
        reading?.incognito == private &&
        security?.sealed != true &&
        (!restricted || security?.session.adultLocked != true) &&
        security?.coverSession == session;
    var revoked = false;
    bool permitted() {
      if (!visible() ||
          !identical(registry.entries, snapshot) ||
          !identical(registry.find(_id), before)) {
        revoked = true;
      }
      return !revoked;
    }

    bool current() => permitted() && route?.isCurrent == true;
    if (_busy || !visible() || route?.isCurrent != true) return;
    if (!permitted()) {
      setState(() => _notice = _Notice.changed);
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
      _sourceIssue = null;
    });
    _Notice? notice;
    var report = _report;
    var submitted = false;
    var closed = false;
    var applyingSet = false;
    try {
      final group = known == null ? await registry.recoverySet(before) : null;
      if (group != null) {
        restricted = group.members.any((row) => row.current.source.adult);
      }
      if (!mounted || !current()) {
        notice = _Notice.changed;
        return;
      }
      if (group != null) {
        final approved = await confirmSourceRollbackSet(
          context,
          registry,
          group,
          current: permitted,
        );
        if (!approved || !mounted) return;
        if (!current()) {
          notice = _Notice.changed;
          return;
        }
        submitted = true;
        applyingSet = true;
        await group.restore(consent: approved);
        if (!mounted) return;
        if (group.members.any(
          (row) => row.current.source.id == _id && row.previous == null,
        )) {
          // A newly installed companion can itself be the entry point. Its
          // review must not keep displaying a package that no longer exists.
          closed = true;
          if (visible() && route?.isCurrent == true) {
            notify(context, context.l10n.sourceRecoverySetDone);
            Navigator.pop(context);
          } else if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
          return;
        }
        if (!visible()) return;
        final installed = registry.entries;
        report = await _read();
        notice = visible() && identical(installed, registry.entries)
            ? _Notice.restoredSet
            : _Notice.changed;
        return;
      }
      final candidate = known ?? await registry.previousVersion(before);
      if (!mounted || !current()) {
        notice = _Notice.changed;
        return;
      }
      if (candidate == null) {
        _sourceIssue = SourceIssue.rollbackUnavailable;
        return;
      }
      final approved = await confirmSourceRollback(
        context,
        before,
        candidate.previous,
      );
      if (!approved || !mounted) return;
      if (!current() || !registry.allows(candidate.previous.source.adult)) {
        notice = _Notice.changed;
        return;
      }
      submitted = true;
      await registry.rollback(before, candidate, consent: approved);
      if (!mounted) return;
      report = await _read();
      if (!mounted) return;
      final previous = candidate.previous.source;
      notice =
          report != null &&
              report.sha256 == previous.sha256 &&
              report.version == previous.version &&
              report.enabled == before.enabled
          ? _Notice.restored
          : _Notice.unverified;
    } on SourceFailure catch (failure) {
      if (applyingSet && failure.issue == SourceIssue.rollbackUnverified) {
        notice = _Notice.setUnverified;
      } else {
        _sourceIssue = failure.issue;
      }
      if (submitted && visible()) report = await _read();
    } catch (_) {
      if (submitted) {
        notice = applyingSet ? _Notice.setUnverified : _Notice.unverified;
        if (visible()) report = await _read();
      } else {
        _sourceIssue = SourceIssue.rollbackInvalid;
      }
    } finally {
      if (mounted && !closed) {
        setState(() {
          _busy = false;
          _notice = notice;
          _report = report;
          if (submitted) _loadPrevious();
        });
      }
    }
  }

  Future<void> _copyReport() async {
    final report = _report;
    if (_busy || report == null) return;
    final preview = _reportText(context.l10n, report);
    setState(() {
      _busy = true;
      _notice = null;
      _sourceIssue = null;
    });
    final latest = await _read();
    if (!mounted || !_active) return;
    if (latest == null || _reportText(context.l10n, latest) != preview) {
      setState(() {
        _report = latest;
        _busy = false;
        _notice = latest == null ? null : _Notice.changed;
      });
      return;
    }
    var notice = _Notice.copied;
    await copyText(
      context,
      preview,
      onFailure: () => notice = _Notice.copyFailed,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = notice;
    });
  }

  Future<void> _showSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SourceSettingsPage(
          source: _item.source,
          backend: widget.backend,
          registry: widget.registry,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _recoverFromRepository() async {
    final repo = _item.repository;
    final backend = widget.backend;
    if (_busy || !_active || repo == null || backend == null) return;
    final registry = widget.registry;
    final before = registry.find(_id);
    setState(() {
      _busy = true;
      _notice = _Notice.fetching;
      _sourceIssue = null;
    });
    _Notice? notice;
    var installing = false;
    var report = _report;
    try {
      final index = await backend.fetchRepositoryIndex(repo);
      if (!mounted || !_active) return;
      final entry = index.current.where((item) => item.id == _id).singleOrNull;
      if (entry == null) {
        notice = _Notice.unlisted;
        return;
      }
      bool available() =>
          !entry.cachedOnly &&
          identical(registry.find(_id), before) &&
          (entry.installable || entry.release != null) &&
          entry.adult == _item.source.adult &&
          registry.allows(entry.requiresAdultAccess);
      if (!available()) {
        notice = _Notice.unavailable;
        return;
      }
      setState(() {
        _busy = false;
        _notice = null;
      });
      final approved = await confirmSourceInstall(
        context,
        entry,
        title: context.l10n.sourceReportRecover,
        registry: registry,
        backend: backend,
      );
      if (!mounted || !_active || !approved) return;
      if (!entry.installable || !available()) {
        notice = _Notice.unavailable;
        return;
      }
      installing = true;
      setState(() => _busy = true);
      final installed = await backend.installFromRepo(
        entry,
        approvedOrigins: entry.origins,
        coverOrigins: entry.coverOrigins,
        repository: repo,
      );
      await registry.reload();
      if (!mounted) return;
      report = await _read();
      if (!mounted) return;
      final live = registry.find(_id);
      bool matches(Source source) =>
          source.id == entry.id &&
          source.version == entry.version &&
          source.sha256 == entry.sha256;
      final verified =
          matches(installed) &&
          live != null &&
          live.repository == repo &&
          matches(live.source) &&
          report != null &&
          !report.localInstall &&
          report.version == entry.version &&
          report.sha256 == entry.sha256;
      notice = verified ? _Notice.installed : _Notice.unverified;
    } catch (error) {
      final issue = SourceFailure.reason(error);
      if (issue == SourceIssue.unavailable || issue == SourceIssue.repoFetch) {
        notice = installing ? _Notice.unverified : _Notice.recoveryFailed;
      } else {
        _sourceIssue = issue;
      }
      if (installing && mounted) report = await _read();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _notice = notice;
          _report = report;
          if (installing) _loadPrevious();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final report = _report;
    final copy = _busy || report == null ? null : _copyReport;
    final notice = _notice;
    final error =
        notice == _Notice.copyFailed ||
        notice == _Notice.unlisted ||
        notice == _Notice.unavailable ||
        notice == _Notice.setUnverified ||
        notice == _Notice.unverified ||
        notice == _Notice.recoveryFailed;

    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.sourceReportTitle,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: s.sourceReportCopyTooltip,
                icon: const Icon(Icons.copy_rounded),
                onPressed: copy,
              ),
            ],
          ),
          Card.filled(
            color: colors.primaryContainer,
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: Row(
                children: [
                  SourceBadge.current(widget.registry, _item.source, size: 64),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MetadataLabel(
                          _item.source.name,
                          maxLines: 2,
                          style: theme.textTheme.titleLarge?.copyWith(
                            color: colors.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (sourceRoleLabel(s, _item.source) case final role?)
                          Text(
                            role,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        const SizedBox(height: Space.xs),
                        Wrap(
                          spacing: Space.sm,
                          runSpacing: Space.xs,
                          children: [
                            for (final tag in [
                              s.sourceInstallVersion(_item.source.version),
                              _item.source.language.toUpperCase(),
                              s.sourceInstallWasm,
                            ])
                              Badge(
                                backgroundColor: colors.primary,
                                textColor: colors.onPrimary,
                                label: Text(tag),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: Space.md),
          if (_busy) LinearProgressIndicator(semanticsLabel: s.loading),
          if (widget.registry.repository case final SourceHealthReader health)
            SourceHealthSection(
              key: ValueKey<InstalledSource>(_item),
              reader: health,
              entry: _item,
              registry: widget.registry,
            ),
          if (widget.registry.repository
              case final SourceRequestControls controls)
            SourceAccessSection(
              key: ObjectKey(_item),
              registry: widget.registry,
              entry: _item,
              backend: controls,
              busy: _busy,
            ),
          if (report != null) ...[
            SettingsGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: Text(s.status),
                  subtitle: Text(report.enabled ? s.enabled : s.disabled),
                ),
                ListTile(
                  leading: const Icon(Icons.language_rounded),
                  title: Text(s.language),
                  subtitle: Text(s.sourceInstallLanguage(report.language)),
                ),
              ],
            ),
            const SizedBox(height: Space.md),
            Text(s.sourceTechnicalDetails, style: theme.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            Text(s.sourceReportPrivacy, style: theme.textTheme.bodySmall),
            const SizedBox(height: Space.sm),
            Card(
              color: colors.surfaceContainerLow,
              elevation: 0,
              shape: const RoundedRectangleBorder(borderRadius: Space.card),
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: SelectableText(
                  _reportText(s, report),
                  key: const ValueKey('source-report-preview'),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
            ActionTile(
              icon: Icons.bug_report_outlined,
              title: s.sourceReportBroken,
              subtitle: s.sourceReportBrokenHint,
              onTap: _busy
                  ? null
                  : () => showProjectLink(context, ProjectLink.issues),
            ),
            if (report.sha256.isEmpty) ...[
              const SizedBox(height: Space.sm),
              Text(
                s.sourceReportMissing,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ],
          ] else if (!_busy)
            Semantics(
              liveRegion: true,
              child: Text(
                s.sourceReportFailed,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.error,
                ),
              ),
            ),
          if (_sourceIssue case final issue?) ...[
            const SizedBox(height: Space.sm),
            Semantics(
              liveRegion: true,
              child: Text(
                issue.label(s),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.error,
                ),
              ),
            ),
          ] else if (notice != null) ...[
            const SizedBox(height: Space.sm),
            Semantics(
              liveRegion: true,
              child: Text(
                notice.label(s),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: error ? colors.error : colors.primary,
                ),
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              if (report != null)
                FilledButton.tonalIcon(
                  onPressed: copy,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(s.sourceReportCopy),
                )
              else if (widget.reader != null && !_busy)
                FilledButton.tonalIcon(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(s.retry),
                ),
              if (widget.backend != null)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _showSettings,
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: Text(s.sourceReportSettings),
                ),
              if (widget.backend != null &&
                  _item.repository != null &&
                  report?.localInstall != true)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _recoverFromRepository,
                  icon: const Icon(Icons.healing_rounded, size: 18),
                  label: Text(s.sourceReportRecover),
                ),
              if (widget.registry.repository is SourceRollbackSet &&
                  _reviewed.source.sha256.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _restore(),
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  label: Text(s.sourceRecoveryReview),
                )
              else if (widget.registry.repository is SourceRollback)
                FutureBuilder<_Previous>(
                  future: _previous,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done ||
                        !identical(widget.registry.find(_id), _reviewed)) {
                      return const SizedBox.shrink();
                    }
                    final review = snapshot.data?.review;
                    if (review == null) {
                      final issue = snapshot.data?.issue;
                      if (issue != null &&
                          _sourceIssue == null &&
                          (issue == SourceIssue.rollbackInvalid ||
                              issue == SourceIssue.dependencyConflict)) {
                        return Text(
                          issue.label(s),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.error,
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    }
                    return OutlinedButton.icon(
                      onPressed: _busy ? null : () => _restore(review),
                      icon: const Icon(Icons.restore_rounded, size: 18),
                      label: Text(s.sourceRollback),
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}
