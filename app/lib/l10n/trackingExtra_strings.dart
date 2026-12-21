part of 'app_strings.dart';

extension TrackingExtraStrings on AppStrings {
  String get trackingExtraSettings => _text(
    'trackingExtra.settings',
    'Tracking sync',
  );
  String get trackingExtraAuto => _text(
    'trackingExtra.auto',
    'Automatic progress updates',
  );
  String get trackingExtraConsent => _text(
    'trackingExtra.consent',
    'Only books you approved for automatic progress on each account can send chapter updates. Status and scores require manual review.',
  );
  String get trackingExtraInterval => _text(
    'trackingExtra.interval',
    'Minimum sync interval',
  );
  String get trackingExtraImmediate => _text(
    'trackingExtra.immediate',
    'Every eligible chapter',
  );
  String get trackingExtraIntervalHint => _text(
    'trackingExtra.intervalHint',
    'Applies across all tracked books when you read. Skipped updates are not queued.',
  );
  String get trackingExtraWifi => _text(
    'trackingExtra.wifi',
    'Automatic updates only on Wi-Fi',
  );
  String get trackingExtraUnsupported => _text(
    'trackingExtra.unsupported',
    'Only Android can check Wi-Fi. When this is on, other platforms pause automatic updates.',
  );
  String get trackingExtraManual => _text(
    'trackingExtra.manual',
    'Manual sync',
  );
  String get trackingExtraReview => _text(
    'trackingExtra.review',
    'Choose an account and book to review progress, status and supported ratings before sending.',
  );
  String get trackingExtraEmpty => _text(
    'trackingExtra.empty',
    'Link a book from its details page to start tracking.',
  );
  String get trackingExtraLast => _text(
    'trackingExtra.last',
    'Last sync attempt',
  );
  String get trackingExtraNone => _text(
    'trackingExtra.none',
    'No sync history',
  );
  String get trackingExtraHistory => _text(
    'trackingExtra.history',
    'Sync history',
  );
  String get trackingExtraClear => _text(
    'trackingExtra.clear',
    'Clear sync history',
  );
  String get trackingExtraClearHint => _text(
    'trackingExtra.clearHint',
    'Remove the local sync log? Accounts, linked books, progress and online entries will be kept.',
  );
}
