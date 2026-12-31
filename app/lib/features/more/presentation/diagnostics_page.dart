import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../library/domain/library_diagnostics.dart';
import '../../platform/platform_services.dart' show AppDeepLink;
import '../../platform/presentation/platform_controls.dart'
    show DeepLinkTesterSection;
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/source_services.dart';
import '../../storage/storage_scope.dart';
import 'info_pages.dart';

part 'local_issue_section.dart';

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({
    super.key,
    required this.library,
    this.registry,
    this.onDeepLink,
  });

  final LibraryRepository library;
  final SourceRegistry? registry;
  final ValueChanged<AppDeepLink>? onDeepLink;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  late Future<LibraryDiagnostics> _loading;
  SourceRegistry get _registry => widget.registry ?? sourceRegistry;
  bool? _sourcesReady;

  @override
  void initState() {
    super.initState();
    _loading = _collect(false);
    unawaited(_loadSources());
  }

  @override
  void didUpdateWidget(DiagnosticsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.library, oldWidget.library)) {
      _loading = _collect(false);
    }
    if (!identical(widget.registry, oldWidget.registry)) {
      _sourcesReady = null;
      unawaited(_loadSources());
    }
  }

  Future<LibraryDiagnostics> _collect(bool check) async {
    final Object reader = widget.library;
    if (reader is LibraryDiagnosticsReader) {
      try {
        return await reader.libraryDiagnostics(checkIntegrity: check);
      } catch (_) {
        // The user can retry even if the native service is temporarily down.
      }
    }
    return const LibraryDiagnostics(LibraryHealth.unavailable);
  }

  void _refresh({bool integrity = false}) {
    setState(() {
      _loading = _collect(integrity);
      if (_sourcesReady == false) {
        _sourcesReady = null;
        unawaited(_loadSources());
      }
    });
  }

  Future<void> _loadSources({bool reload = false}) async {
    final registry = _registry;
    var loaded = false;
    try {
      if (reload) {
        await registry.reload();
      } else {
        await registry.load();
      }
      loaded = true;
    } catch (_) {
      // The library summary remains useful if the source registry is unreadable.
    }
    if (!mounted || !identical(registry, _registry)) return;
    setState(() => _sourcesReady = loaded);
    if (reload) {
      final s = context.l10n;
      notify(
        context,
        loaded ? s.diagnosticsReloaded : s.diagnosticsReloadFailed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return FutureBuilder<LibraryDiagnostics>(
      key: ObjectKey(widget.library),
      future: _loading,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final busy = snapshot.connectionState != ConnectionState.done;
        return Scaffold(
          appBar: AppBar(
            title: Text(s.diagnosticsTitle),
            actions: [
              IconButton(
                tooltip: s.diagnosticsRefresh,
                onPressed: busy ? null : _refresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: data == null
              ? const Center(child: LoadingSpinner())
              : StreamBuilder<void>(
                  stream: _registry.changes,
                  builder: (context, _) => _details(context, data, busy),
                ),
        );
      },
    );
  }

  _Report _report(AppStrings s, LibraryDiagnostics data) {
    final sources = _registry.entries;
    return _Report(
      s,
      data,
      _sourcesReady == true
          ? s.diagnosticsSourceCounts(
              sources.where((e) => e.enabled).length,
              sources.length,
            )
          : s.diagnosticsUnknown,
    );
  }

  Widget _details(BuildContext context, LibraryDiagnostics data, bool busy) {
    final s = context.l10n;
    final summary = _report(s, data);
    final counts = data.counts;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final request = _loading;
    final Object library = widget.library;
    final reading = library is LocalIssueStore
        ? ReadingScope.maybeOf(context)
        : null;
    bool canInspect() =>
        context.mounted &&
        mounted &&
        identical(library, widget.library) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        reading?.incognito == false;
    final canCopy = !busy && _sourcesReady != null && security?.sealed != true;
    Future<void> copy(LocalIssueCounts? issues) async {
      // The lock and source visibility can change before the next frame.
      if (!context.mounted ||
          !mounted ||
          !canCopy ||
          ModalRoute.isCurrentOf(context) != true ||
          !identical(security, SecurityScope.maybeOf(context)) ||
          security?.sealed == true ||
          security?.coverSession != session ||
          request != _loading ||
          issues != null && (!issues.enabled || !canInspect()) ||
          _sourcesReady == null) {
        return;
      }
      await copyText(
        context,
        [
          _report(s, data).text,
          if (issues != null) _issueTotals(s, issues),
        ].join('\n'),
        success: s.diagnosticsCopied,
      );
    }

    final destination =
        StorageScope.of(context)?.label ?? s.diagnosticsAppStorage;
    String lock(bool? enabled) => enabled == null
        ? s.diagnosticsUnknown
        : enabled
        ? s.enabled
        : s.off;
    final profile = security != null && security.ready
        ? security.profile
        : null;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.sm,
            Space.lg,
            Space.xl,
          ),
          children: [
            SectionHeader(s.diagnosticsRuntime, icon: Icons.memory_rounded),
            SettingsGroup(
              children: [
                _metric(
                  Icons.memory_rounded,
                  s.diagnosticsPlatform,
                  summary.runtime,
                ),
                _metric(
                  Icons.folder_outlined,
                  s.diagnosticsDestination,
                  destination,
                ),
              ],
            ),
            const SizedBox(height: Space.lg),
            SectionHeader(
              s.diagnosticsHealth,
              icon: Icons.favorite_border_rounded,
            ),
            SettingsGroup(
              children: [
                _metric(
                  Icons.auto_stories_outlined,
                  s.books,
                  counts == null ? s.diagnosticsUnknown : summary.books(counts),
                ),
                _metric(
                  Icons.menu_book_outlined,
                  s.chapters,
                  counts == null
                      ? s.diagnosticsUnknown
                      : summary.chapters(counts),
                ),
                _metric(
                  Icons.category_outlined,
                  s.categories,
                  counts == null
                      ? s.diagnosticsUnknown
                      : s.formatNumber(counts.categories),
                ),
                _metric(
                  Icons.storage_rounded,
                  s.diagnosticsSchema,
                  data.schemaVersion == 0
                      ? s.diagnosticsUnknown
                      : s.formatNumber(data.schemaVersion),
                ),
              ],
            ),
            const SizedBox(height: Space.lg),
            SectionHeader(s.diagnosticsPrivacy, icon: Icons.shield_outlined),
            SettingsGroup(
              children: [
                _metric(
                  Icons.extension_outlined,
                  s.diagnosticsSources,
                  summary.sources,
                ),
                _metric(
                  Icons.download_outlined,
                  s.diagnosticsQueue,
                  counts == null
                      ? s.diagnosticsUnknown
                      : s.formatNumber(counts.queuedDownloads),
                ),
                _metric(
                  Icons.lock_outline_rounded,
                  s.appLock,
                  lock(profile?.protected),
                ),
                _metric(
                  Icons.lock_outline_rounded,
                  s.adultContentLock,
                  lock(profile?.adultLock),
                ),
              ],
            ),
            const SizedBox(height: Space.lg),
            SectionHeader(s.diagnosticsChecks, icon: Icons.healing_rounded),
            SettingsGroup(
              children: [
                _metric(
                  Icons.fact_check_outlined,
                  s.diagnosticsIntegrity,
                  busy ? s.diagnosticsChecking : summary.status,
                ),
                ActionTile(
                  icon: Icons.fact_check_outlined,
                  title: s.diagnosticsCheck,
                  subtitle: s.diagnosticsCheckHint,
                  onTap: busy ? null : () => _refresh(integrity: true),
                ),
                ActionTile(
                  icon: Icons.restart_alt_rounded,
                  title: s.diagnosticsReload,
                  subtitle: s.diagnosticsReloadHint,
                  onTap: _sourcesReady == null
                      ? null
                      : () {
                          setState(() => _sourcesReady = null);
                          unawaited(_loadSources(reload: true));
                        },
                ),
              ],
            ),
            if (!busy &&
                counts != null &&
                (data.status == LibraryHealth.counted ||
                    data.status == LibraryHealth.healthy)) ...[
              const SizedBox(height: Space.lg),
              SectionHeader(s.diagnosticsWork, icon: Icons.storage_rounded),
              _workDetails(s, data.runtime),
            ],
            const SizedBox(height: Space.lg),
            SectionHeader(s.diagnosticsBuild, icon: Icons.info_outline_rounded),
            SettingsGroup(
              children: [
                _metric(
                  Icons.info_outline_rounded,
                  s.diagnosticsVersion(AboutPage.appVersion),
                  s.diagnosticsRelease,
                ),
                ActionTile(
                  icon: Icons.new_releases_outlined,
                  title: s.diagnosticsChangelog,
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const ChangelogPage()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.lg),
            if (library is LocalIssueStore && canInspect())
              _LocalIssueSection(
                key: ValueKey((library, reading, security, session)),
                store: library,
                allowed: canInspect,
                refresh: request,
                copy: canCopy ? copy : null,
              )
            else
              _reportActions(context, canCopy ? () => copy(null) : null),
            const SizedBox(height: Space.lg),
            DeepLinkTesterSection(onDeepLink: widget.onDeepLink),
          ],
        ),
      ),
    );
  }
}

Widget _metric(IconData icon, String name, String value) =>
    ListTile(leading: Icon(icon), title: Text(name), subtitle: Text(value));

Widget _workDetails(AppStrings s, LibraryRuntime? work) => SettingsGroup(
  children: [
    if (work == null)
      _metric(
        Icons.info_outline_rounded,
        s.diagnosticsUnknown,
        s.diagnosticsRuntimeUnavailable,
      )
    else ...[
      _metric(
        Icons.storage_rounded,
        s.diagnosticsFiles,
        s.diagnosticsFileSizes(work.databaseBytes, work.walBytes),
      ),
      _metric(
        Icons.cached_rounded,
        s.diagnosticsCache,
        s.diagnosticsCacheSizes(
          work.sourceCacheFiles,
          work.sourceCacheBytes,
          partial: work.sourceCacheTruncated,
        ),
      ),
      _metric(
        Icons.download_outlined,
        s.diagnosticsDownloadJobs,
        s.diagnosticsJobCounts(
          work.queuedDownloads,
          work.pausedDownloads,
          work.failedDownloads,
        ),
      ),
      _metric(
        Icons.menu_book_outlined,
        s.diagnosticsPendingChapters,
        s.diagnosticsJobCounts(
          work.queuedChapters,
          work.pausedChapters,
          work.failedChapters,
        ),
      ),
      _metric(
        Icons.translate_rounded,
        work.translationsPaused
            ? s.diagnosticsTranslationsPaused
            : s.diagnosticsTranslationJobs,
        s.diagnosticsTranslationCounts(
          work.queuedTranslations,
          work.runningTranslations,
          work.completedTranslations,
          work.failedTranslations,
          work.cancelledTranslations,
        ),
      ),
    ],
  ],
);

/// Keep local paths and lock settings outside the copyable summary.
final class _Report {
  const _Report(this.s, this.data, this.sources);

  final AppStrings s;
  final LibraryDiagnostics data;
  final String sources;

  String get runtime => kIsWeb
      ? s.diagnosticsWeb
      : switch (defaultTargetPlatform) {
          TargetPlatform.android => s.diagnosticsAndroid,
          TargetPlatform.windows => s.diagnosticsWindows,
          TargetPlatform.linux => s.diagnosticsLinux,
          TargetPlatform.macOS => s.diagnosticsMacos,
          TargetPlatform.iOS => s.diagnosticsIos,
          TargetPlatform.fuchsia => s.diagnosticsFuchsia,
        };

  String get status => switch (data.status) {
    LibraryHealth.preview => s.diagnosticsPreview,
    LibraryHealth.counted => s.diagnosticsNotChecked,
    LibraryHealth.healthy => s.diagnosticsHealthy,
    LibraryHealth.missing => s.diagnosticsMissing,
    LibraryHealth.busy => s.diagnosticsBusy,
    LibraryHealth.timedOut => s.diagnosticsTimedOut,
    LibraryHealth.unavailable => s.diagnosticsUnavailable,
    LibraryHealth.needsUpgrade => s.diagnosticsOlder,
    LibraryHealth.newerSchema => s.diagnosticsNewer,
    LibraryHealth.damaged => s.diagnosticsDamaged,
    LibraryHealth.inconsistent => s.diagnosticsInconsistent,
  };

  String books(LibraryCounts totals) =>
      s.diagnosticsBooks(totals.books, totals.linkedBooks);
  String chapters(LibraryCounts totals) => s.diagnosticsChapters(
    totals.chapters,
    totals.downloadedChapters,
    totals.unreadChapters,
  );

  String get text => [
    s.diagnosticsReport,
    s.diagnosticsVersion(AboutPage.appVersion),
    s.diagnosticsLine(s.diagnosticsPlatform, runtime),
    if (data.schemaVersion > 0)
      s.diagnosticsLine(
        s.diagnosticsSchema,
        s.formatNumber(data.schemaVersion),
      ),
    if (data.counts case final totals?) ...[
      s.diagnosticsLine(s.books, books(totals)),
      s.diagnosticsLine(s.chapters, chapters(totals)),
      s.diagnosticsLine(s.categories, s.formatNumber(totals.categories)),
      s.diagnosticsLine(
        s.diagnosticsQueue,
        s.formatNumber(totals.queuedDownloads),
      ),
    ],
    s.diagnosticsLine(s.diagnosticsSources, sources),
    s.diagnosticsLine(s.diagnosticsIntegrity, status),
  ].join('\n');
}
