part of 'app_strings.dart';

extension BookFlowStrings on AppStrings {
  String get bookFlowRepairWarning => _text(
    'bookFlow.repairWarning',
    'Re-downloading contacts the source and replaces the selected offline copies when the downloads succeed. Missing chapters are not included.',
  );

  String get bookFlowDownloadHint => _text(
    'bookFlow.downloadHint',
    'Only linked chapters that aren’t already saved on this device will download. Existing copies stay unchanged.',
  );

  String bookFlowEligible(int count, int total) => _text(
    'bookFlow.eligible',
    'Eligible for download: {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );

  String get bookFlowCurrentEdition => _text(
    'bookFlow.currentEdition',
    'Current edition',
  );

  String get bookFlowTargetEdition => _text(
    'bookFlow.targetEdition',
    'Replacement edition',
  );

  String get bookFlowProposedEdition => _text(
    'bookFlow.proposedEdition',
    'Proposed edition',
  );

  String get bookFlowReviewedMigration => _text(
    'bookFlow.reviewedMigration',
    'I’ve reviewed the replacement edition and chapter matches.',
  );

  String get bookFlowImportRetryHint => _text(
    'bookFlow.importRetryHint',
    'To retry, choose Import books again and select only the failed or skipped files.',
  );

  String bookFlowLibraryBook(int id, String title) => _text(
    'bookFlow.libraryBook',
    'Library book #{0} · {1}',
    [formatNumber(id), title],
  );

  String bookFlowCopyFrom(String edition) => _text(
    'bookFlow.copyFrom',
    'Copy from {0}',
    [edition],
  );

  String bookFlowChapterPair(int missing, String title, int source, String otherTitle) => _text(
    'bookFlow.chapterPair',
    'Missing chapter #{0} · {1}\nCopy from chapter #{2} · {3}',
    [formatNumber(missing), title, formatNumber(source), otherTitle],
  );

  String get bookFlowRestoreChoice => _text(
    'bookFlow.restoreChoice',
    'Review my unsaved choice',
  );

  String get bookFlowInheritHint => _text(
    'bookFlow.inheritHint',
    'Use the library schedule and its exclusions. This won’t turn on automatic updates.',
  );

  String bookFlowMinimumHours(int hours) => _text(
    'bookFlow.minimumHours',
    'At least {0} h',
    [formatNumber(hours)],
  );
}
