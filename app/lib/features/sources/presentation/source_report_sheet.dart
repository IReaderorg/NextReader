import 'package:material_ui/material_ui.dart';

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
import 'shared.dart' show SourceIssueLabel, sourceAccess;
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
  late Future<_Previous> _previous;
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
    _previous = _readPrevious(_reviewed);
  }

  Future<_Previous> _readPrevious(InstalledSource current) async {
    try {
      final review = await widget.registry.previousVersion(current);
      return (review: review, issue: null);
    } catch (error) {
      return (review: null, issue: SourceFailure.reason(error));
    }
  }

  Future<void> _restore(SourceRollbackCandidate candidate) async {
    final before = _reviewed;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        _active &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        identical(widget.registry.find(_id), before) &&
        widget.registry.allows(candidate.previous.source.adult);
    if (_busy || !current()) return;
    final registry = widget.registry;
    setState(() {
      _busy = true;
      _notice = null;
      _sourceIssue = null;
    });
    _Notice? notice;
    var report = _report;
    var submitted = false;
    try {
      final approved = await confirmSourceRollback(
        context,
        before,
        candidate.previous,
      );
      if (!approved || !mounted) return;
      if (!current()) {
        notice = _Notice.changed;
        return;
      }
      submitted = true;
      await registry.rollback(before, candidate, consent: approved);
      if (!mounted) return;
      report = await _read();
      if (!mounted) return;
      final previous = candidate.previous.source;
      notice = report != null &&
              report.sha256 == previous.sha256 &&
              report.version == previous.version &&
              report.enabled == before.enabled
          ? _Notice.restored
          : _Notice.unverified;
    } on SourceFailure catch (failure) {
      _sourceIssue = failure.issue;
      if (mounted && submitted) report = await _read();
    } catch (_) {
      notice = _Notice.unverified;
      if (mounted && submitted) report = await _read();
    } finally {
      if (mounted) {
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
          identical(registry.find(_id), before) &&
          (entry.installable || entry.release != null) &&
          entry.adult == _item.source.adult &&
          registry.allows(entry.adult);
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
          if (widget.registry.repository case final SourceRequestControls controls)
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
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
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
              if (widget.registry.repository is SourceRollback)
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
                      if (issue == SourceIssue.rollbackInvalid &&
                          _sourceIssue == null) {
                        return Text(
                          s.sourceRollbackInvalid,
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
