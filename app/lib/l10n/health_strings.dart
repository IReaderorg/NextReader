part of 'app_strings.dart';

extension HealthStrings on AppStrings {
  String get healthCheck => _text('health.check', 'Check chapter health');
  String get healthTitle => _text('health.title', 'Chapter health');
  String get healthCopy => _text('health.copy', 'Copy report');
  String get healthQueueFailed =>
      _text('health.queueFailed', 'Could not queue chapter re-downloads.');
  String get healthRepairChanged => _text(
    'health.repairChanged',
    'The offline copy or its source changed. Checking the chapters again.',
  );
  String get healthRepairLimit => _text(
    'health.repairLimit',
    'The queue is full or these chapters are too large to repair together. '
        'Your offline copies are unchanged.',
  );
  String get healthScanFailed =>
      _text('health.scanFailed', 'Could not check downloaded chapters.');
  String get healthChecking => _text('health.checking', 'Checking chapters…');
  String get healthNone => _text(
    'health.none',
    'No downloaded chapters to inspect yet. Download chapters to check them for missing or broken text.',
  );
  String get healthRepairing => _text('health.repairing', 'Re-downloading…');
  String get healthEmpty => _text('health.empty', 'Empty');
  String get healthTooShort => _text('health.tooShort', 'Too short');
  String get healthErrorPage => _text('health.errorPage', 'Error page');
  String get healthGarbled => _text('health.garbled', 'Garbled text');
  String get healthNoText =>
      _text('health.noText', 'Chapter has no readable text');
  String get healthUnreadable =>
      _text('health.unreadable', 'Could not read offline chapter data');
  String get healthPageError => _text(
    'health.pageError',
    'Looks like an HTTP or verification error page',
  );
  String get healthHtml =>
      _text('health.html', 'Contains unparsed HTML markup');

  String healthProgress(int done, int total) => _text(
    'health.progress',
    'Scanned {0} of {1} downloaded chapters…',
    [formatNumber(done), formatNumber(total)],
  );

  String healthHealthy(int count) =>
      _text('health.healthy', 'Healthy: {0}', [formatNumber(count)]);

  String healthIssues(int count) =>
      _text('health.issues', 'Issues: {0}', [formatNumber(count)]);

  String healthMissing(int count) =>
      _text('health.missing', 'Not downloaded: {0}', [formatNumber(count)]);

  String healthChapterTitle(int chapter, String title) => _text(
    'health.chapterTitle',
    '#{0} · {1}',
    [formatNumber(chapter), title],
  );

  String healthRepair(int count) =>
      _text('health.repair', 'Re-download {0}', [formatNumber(count)]);

  String healthIssue(String label, String detail) =>
      _text('health.issue', '{0} — {1}', [label, detail]);

  String healthLength(int words, int characters) => _text(
    'health.length',
    '{0} ({1})',
    [healthWords(words), healthCharacters(characters)],
  );

  String healthReportHeading(String bookTitle) =>
      _text('health.reportHeading', 'Chapter Health Report — {0}', [bookTitle]);

  String healthReportStats({
    required int total,
    required int scanned,
    required int healthy,
    required int issues,
    required int missing,
  }) => _text(
    'health.reportStats',
    'Total: {0} | Scanned: {1} | Healthy: {2} | Issues: {3} | Not downloaded: {4}',
    [
      formatNumber(total),
      formatNumber(scanned),
      formatNumber(healthy),
      formatNumber(issues),
      formatNumber(missing),
    ],
  );

  String healthReportIssue(
    int chapter,
    String title,
    String label,
    String detail,
  ) => _text('health.reportIssue', '- #{0} {1}: {2} ({3})', [
    formatNumber(chapter),
    title,
    label,
    detail,
  ]);

  String healthAllGood(int count) => _plural('health.allGood', count, const {
    'one': '{0} downloaded chapter looks healthy.',
    'other': 'All {0} downloaded chapters look healthy.',
  });

  String healthQueued(int count) => _plural('health.queued', count, const {
    'one': 'Queued {0} chapter for re-download.',
    'other': 'Queued {0} chapters for re-download.',
  });

  String healthReplacements(int count) =>
      _plural('health.replacements', count, const {
        'one': 'Contains {0} corrupted replacement character',
        'other': 'Contains {0} corrupted replacement characters',
      });

  String healthWords(int count) => _plural('health.words', count, const {
    'one': '{0} word',
    'other': '{0} words',
  });

  String healthCharacters(int count) => _plural(
    'health.characters',
    count,
    const {'one': '{0} character', 'other': '{0} characters'},
  );
}
