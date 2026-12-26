part of 'app_strings.dart';

extension BookUpdateStrings on AppStrings {
  String get bookUpdatePolicy => _text('bookUpdate.policy', 'Book updates');
  String get bookUpdateInherit =>
      _text('bookUpdate.inherit', 'Follow library settings');
  String get bookUpdateManual => _text('bookUpdate.manual', 'Manual updates');
  String get bookUpdateManualHint => _text(
    'bookUpdate.manualHint',
    'Skip scheduled checks. Bulk and individual refreshes still work.',
  );
  String get bookUpdatePaused => _text('bookUpdate.paused', 'Pause updates');
  String get bookUpdatePausedHint => _text(
    'bookUpdate.pausedHint',
    'Skip scheduled checks and bulk refreshes. You can still refresh this book directly.',
  );
  String get bookUpdateInterval =>
      _text('bookUpdate.interval', 'Minimum interval');
  String get bookUpdateIntervalHint => _text(
    'bookUpdate.intervalHint',
    'Wait this long after the last update before another scheduled check. You can still refresh manually.',
  );
  String get bookUpdateInvalid =>
      _text('bookUpdate.invalid', 'Enter an interval from 1 to 8,760 hours.');
  String get bookUpdateStale => _text(
    'bookUpdate.stale',
    'The book link or its update settings changed. Refresh and try again.',
  );
  String get bookUpdateFailed =>
      _text('bookUpdate.failed', 'Couldn’t load or save update settings.');
  String get bookUpdateSaved =>
      _text('bookUpdate.saved', 'Book update settings saved.');
  String bookUpdateSkipped(String v0) =>
      _text('bookUpdate.skipped', 'Skipped · {0}', [v0]);
}
