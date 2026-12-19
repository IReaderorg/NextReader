part of 'app_strings.dart';

extension DiagnosticsStrings on AppStrings {
  String get diagnosticsWork =>
      _text('diagnostics.work', 'Storage and saved queues');
  String get diagnosticsRuntimeUnavailable => _text(
    'diagnostics.runtimeUnavailable',
    'Storage and queue details are unavailable. Refresh diagnostics to try again.',
  );
  String get diagnosticsFiles => _text('diagnostics.files', 'Library files');
  String get diagnosticsCache => _text('diagnostics.cache', 'Source cache');
  String get diagnosticsDownloadJobs =>
      _text('diagnostics.downloadJobs', 'Download jobs');
  String get diagnosticsPendingChapters =>
      _text('diagnostics.pendingChapters', 'Pending chapters');
  String get diagnosticsTranslationJobs =>
      _text('diagnostics.translationJobs', 'Translation jobs');
  String get diagnosticsTranslationsPaused =>
      _text('diagnostics.translationsPaused', 'Translation queue paused');
  String diagnosticsFileSizes(int database, int wal) => _text(
    'diagnostics.fileSizes',
    'Database {0} B · Write-ahead log {1} B',
    [formatNumber(database), formatNumber(wal)],
  );
  String diagnosticsCacheSizes(int files, int bytes, {required bool partial}) {
    final values = [formatNumber(files), formatNumber(bytes)];
    return partial
        ? _text(
            'diagnostics.cachePartial',
            'Partial count · Files {0} · Size {1} B',
            values,
          )
        : _text('diagnostics.cacheSizes', 'Files {0} · Size {1} B', values);
  }

  String diagnosticsJobCounts(int queued, int paused, int failed) => _text(
    'diagnostics.jobCounts',
    'Queued {0} · Paused {1} · Failed {2}',
    [formatNumber(queued), formatNumber(paused), formatNumber(failed)],
  );
  String diagnosticsTranslationCounts(
    int queued,
    int running,
    int completed,
    int failed,
    int cancelled,
  ) => _text(
    'diagnostics.translationCounts',
    'Queued {0} · Marked running {1} · Completed {2} · Failed {3} · Cancelled {4}',
    [
      formatNumber(queued),
      formatNumber(running),
      formatNumber(completed),
      formatNumber(failed),
      formatNumber(cancelled),
    ],
  );

  String get diagnosticsPreview =>
      _text('diagnostics.preview', 'A preview has no database to check.');
  String get diagnosticsSupport =>
      _text('diagnostics.support', 'Information and support');
  String get diagnosticsShortcuts =>
      _text('diagnostics.shortcuts', 'Keyboard shortcuts');
  String get diagnosticsShortcutsHint => _text(
    'diagnostics.shortcutsHint',
    'Ctrl+K command palette · Ctrl+1..5 tabs',
  );
  String get diagnosticsHelp => _text('diagnostics.help', 'Help & FAQ');
  String get diagnosticsHelpHint => _text(
    'diagnostics.helpHint',
    'WASM sources, backups, translation and speech',
  );
  String diagnosticsAbout(String version) => _text(
    'diagnostics.about',
    'NextReader {0} · Changelog & licenses',
    [version],
  );
  String get diagnosticsTitle => _text('diagnostics.title', 'Diagnostics');
  String get diagnosticsHint =>
      _text('diagnostics.hint', 'Runtime, library health and copyable report');
  String get diagnosticsReport =>
      _text('diagnostics.report', 'NextReader Diagnostics');
  String get diagnosticsRefresh =>
      _text('diagnostics.refresh', 'Refresh diagnostics');
  String get diagnosticsRuntime => _text('diagnostics.runtime', 'Runtime');
  String get diagnosticsPlatform => _text('diagnostics.platform', 'Platform');
  String get diagnosticsWeb =>
      _text('diagnostics.web', 'Web (nextreader-server)');
  String get diagnosticsAndroid => _text('diagnostics.android', 'Android');
  String get diagnosticsWindows => _text('diagnostics.windows', 'Windows');
  String get diagnosticsLinux => _text('diagnostics.linux', 'Linux');
  String get diagnosticsMacos => _text('diagnostics.macos', 'macOS');
  String get diagnosticsIos => _text('diagnostics.ios', 'iOS');
  String get diagnosticsFuchsia => _text('diagnostics.fuchsia', 'Fuchsia');
  String get diagnosticsDestination =>
      _text('diagnostics.destination', 'Backup destination');
  String get diagnosticsAppStorage =>
      _text('diagnostics.appStorage', 'App storage');
  String get diagnosticsHealth => _text('diagnostics.health', 'Library health');
  String diagnosticsBooks(int total, int linked) => _text(
    'diagnostics.books',
    '{0} total · {1} linked · {2} local',
    [formatNumber(total), formatNumber(linked), formatNumber(total - linked)],
  );
  String diagnosticsChapters(int total, int downloaded, int unread) => _text(
    'diagnostics.chapters',
    '{0} total · {1} offline · {2} unread',
    [formatNumber(total), formatNumber(downloaded), formatNumber(unread)],
  );
  String get diagnosticsPrivacy =>
      _text('diagnostics.privacy', 'Sources and privacy');
  String get diagnosticsSources =>
      _text('diagnostics.sources', 'External WASM sources');
  String diagnosticsSourceCounts(int enabled, int total) => _text(
    'diagnostics.sourceCounts',
    '{0} enabled · {1} visible',
    [formatNumber(enabled), formatNumber(total)],
  );
  String get diagnosticsQueue =>
      _text('diagnostics.queue', 'Download queue entries');
  String get diagnosticsUnknown => _text('diagnostics.unknown', 'Unavailable');
  String get diagnosticsChecks =>
      _text('diagnostics.checks', 'Checks and recovery');
  String get diagnosticsIntegrity =>
      _text('diagnostics.integrity', 'Database integrity');
  String get diagnosticsNotChecked => _text(
    'diagnostics.notChecked',
    'These counts have not been checked for integrity.',
  );
  String get diagnosticsCheck =>
      _text('diagnostics.check', 'Run integrity check');
  String get diagnosticsCheckHint => _text(
    'diagnostics.checkHint',
    'Check SQLite pages, chapter counts and library relationships.',
  );
  String get diagnosticsChecking =>
      _text('diagnostics.checking', 'Checking the database…');
  String get diagnosticsHealthy => _text(
    'diagnostics.healthy',
    'SQLite quick check and library relationship checks passed.',
  );
  String get diagnosticsMissing => _text(
    'diagnostics.missing',
    'No library database was found. Check the storage location.',
  );
  String get diagnosticsBusy => _text(
    'diagnostics.busy',
    'The library is busy. Wait for other operations to finish and try again.',
  );
  String get diagnosticsTimedOut => _text(
    'diagnostics.timedOut',
    'The check took too long. Pause background work and try again.',
  );
  String get diagnosticsUnavailable => _text(
    'diagnostics.unavailable',
    'Could not read the library. Check storage access and try again.',
  );
  String get diagnosticsOlder => _text(
    'diagnostics.older',
    'This library needs an upgrade. Reopen the library before running the check.',
  );
  String get diagnosticsNewer => _text(
    'diagnostics.newer',
    'This library was created by a newer version. Open it in that version.',
  );
  String get diagnosticsDamaged => _text(
    'diagnostics.damaged',
    'SQLite found damage. Keep the original files and recover from a known good backup.',
  );
  String get diagnosticsInconsistent => _text(
    'diagnostics.inconsistent',
    'Some library records disagree. Keep the original files and review your backups.',
  );
  String get diagnosticsReload =>
      _text('diagnostics.reload', 'Reload WASM source registry');
  String get diagnosticsReloadHint => _text(
    'diagnostics.reloadHint',
    'Read installed packages again without deleting books.',
  );
  String get diagnosticsReloaded =>
      _text('diagnostics.reloaded', 'Reloaded the source registry.');
  String get diagnosticsReloadFailed => _text(
    'diagnostics.reloadFailed',
    'Could not reload the source registry.',
  );
  String get diagnosticsBuild =>
      _text('diagnostics.build', 'Installed version');
  String diagnosticsVersion(String version) =>
      _text('diagnostics.version', 'NextReader v{0}', [version]);
  String get diagnosticsRelease =>
      _text('diagnostics.release', 'This build has no online update feed.');
  String get diagnosticsChangelog =>
      _text('diagnostics.changelog', 'View changelog');
  String get diagnosticsCopy =>
      _text('diagnostics.copy', 'Copy diagnostic report');
  String get diagnosticsCopied =>
      _text('diagnostics.copied', 'Diagnostic report copied');
  String get diagnosticsCopyHint => _text(
    'diagnostics.copyHint',
    'The report includes the app version, platform, counts and check result. It omits paths, lock settings, titles and account details.',
  );
  String diagnosticsLine(String label, String value) =>
      _text('diagnostics.line', '{0}: {1}', [label, value]);
  String get diagnosticsSchema => _text('diagnostics.schema', 'Library schema');
}
