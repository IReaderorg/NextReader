part of 'app_strings.dart';

extension TrackingExtraStrings on AppStrings {
  String get trackingExtraSettings =>
      _text('trackingExtra.settings', 'Tracking sync');
  String get trackingExtraAuto =>
      _text('trackingExtra.auto', 'Automatic progress updates');
  String get trackingExtraConsent => _text(
    'trackingExtra.consent',
    'Only books you approved for automatic progress on each account can send chapter updates. Status and scores require manual review.',
  );
  String get trackingExtraInterval =>
      _text('trackingExtra.interval', 'Minimum sync interval');
  String get trackingExtraImmediate =>
      _text('trackingExtra.immediate', 'Every eligible chapter');
  String get trackingExtraIntervalHint => _text(
    'trackingExtra.intervalHint',
    'Applies across all tracked books when you read. Skipped updates are not queued.',
  );
  String get trackingExtraWifi =>
      _text('trackingExtra.wifi', 'Automatic updates only on Wi-Fi');
  String get trackingExtraUnsupported => _text(
    'trackingExtra.unsupported',
    'Only Android can check Wi-Fi. When this is on, other platforms pause automatic updates.',
  );
  String get trackingExtraManual =>
      _text('trackingExtra.manual', 'Manual sync');
  String get trackingExtraReview => _text(
    'trackingExtra.review',
    'Choose an account to review progress. Open one book to change its status or rating.',
  );
  String get trackingExtraSelectProgress => _text(
    'trackingExtra.selectProgress',
    'Select books to sync progress',
  );
  String trackingExtraSelectionLimit(int limit) => _text(
    'trackingExtra.selectionLimit',
    'Choose up to {0} books. Searching keeps your selections.',
    [formatNumber(limit)],
  );
  String get trackingExtraReviewProgress =>
      _text('trackingExtra.reviewProgress', 'Review progress');
  String trackingExtraEligible(int count, int total) => _text(
    'trackingExtra.eligible',
    'Ready to advance · {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );
  String get trackingExtraProgressHint => _text(
    'trackingExtra.progressHint',
    'Each update checks the last known progress against the tracker. Only the chapter changes. Status and ratings stay the same.',
  );
  String trackingExtraAdvance(int from, int to) => _text(
    'trackingExtra.advance',
    'From chapter {0} to chapter {1}',
    [formatNumber(from), formatNumber(to)],
  );
  String get trackingExtraMissing => _text(
    'trackingExtra.missing',
    'Skipped. No tracker progress is saved. Review this book individually.',
  );
  String get trackingExtraInactive => _text(
    'trackingExtra.inactive',
    'Skipped. The status must be Reading or Rereading.',
  );
  String get trackingExtraNotAhead => _text(
    'trackingExtra.notAhead',
    'Skipped. The tracker is already at this chapter or further ahead.',
  );
  String get trackingExtraBeyondTotal => _text(
    'trackingExtra.beyondTotal',
    'Skipped. The chapter exceeds the book or tracker limit.',
  );
  String get trackingExtraShared => _text(
    'trackingExtra.shared',
    'Skipped. Another local book links to this tracker title.',
  );
  String trackingExtraConfirmed(int count, int total) => _text(
    'trackingExtra.confirmed',
    'Updates confirmed · {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );
  String get trackingExtraStop =>
      _text('trackingExtra.stop', 'Stop after this book');
  String get trackingExtraStopped => _text(
    'trackingExtra.stopped',
    'Sync stopped. No remaining updates were sent.',
  );
  String trackingExtraUnconfirmed(String title) => _text(
    'trackingExtra.unconfirmed',
    'Couldn’t confirm the update for “{0}”. Check the tracker before retrying. No later updates were sent.',
    ['\u2068$title\u2069'],
  );
  String get trackingExtraUpgrade => _text(
    'trackingExtra.upgrade',
    'Multi-book review is unavailable. Update Omnira or the reader server, or review books individually.',
  );
  String get trackingExtraEmpty => _text(
    'trackingExtra.empty',
    'Link a book from its details page to start tracking.',
  );
  String get trackingExtraLast =>
      _text('trackingExtra.last', 'Last sync attempt');
  String get trackingExtraNone =>
      _text('trackingExtra.none', 'No sync history');
  String get trackingExtraHistory =>
      _text('trackingExtra.history', 'Sync history');
  String get trackingExtraClear =>
      _text('trackingExtra.clear', 'Clear sync history');
  String get trackingExtraClearHint => _text(
    'trackingExtra.clearHint',
    'Remove the local sync log? Accounts, linked books, progress and online entries will be kept.',
  );
}
