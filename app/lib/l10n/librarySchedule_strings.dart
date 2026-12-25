part of 'app_strings.dart';

extension LibraryScheduleStrings on AppStrings {
  String get scheduleLibrary =>
      _text('librarySchedule.library', 'Automatic library updates');
  String get scheduleDirection =>
      _text('librarySchedule.direction', 'Sort direction');
  String get scheduleTwoDays =>
      _text('librarySchedule.twoDays', 'Every two days');
  String get scheduleInterval =>
      _text('librarySchedule.interval', 'Update interval');
  String get scheduleSkip =>
      _text('librarySchedule.skip', 'Skip books without chapters');
  String get scheduleQueue =>
      _text('librarySchedule.queue', 'Queue new chapters for review');
  String get scheduleQueueHint => _text(
    'librarySchedule.queueHint',
    'New chapters stay paused until you approve their download in the app.',
  );
  String scheduleConsent(int count) => _text(
    'librarySchedule.consent',
    'Eligible public sources you approved: {0}. Allow Android to contact them in the background to check for new chapters? Mature sources are excluded.',
    [formatNumber(count)],
  );
  String get scheduleMobile =>
      _text('librarySchedule.mobile', 'Updates may use mobile data.');
  String get scheduleAlerts =>
      _text('librarySchedule.alerts', 'Notify me when library updates finish');
  String get scheduleDone =>
      _text('librarySchedule.done', 'Library update finished');
  String get scheduleUnavailable => _text(
    'librarySchedule.unavailable',
    'No eligible books. Check the permissions for your public sources.',
  );
  String get scheduleChanged => _text(
    'librarySchedule.changed',
    'The approval expired or the sources changed. Review the schedule again.',
  );
  String get scheduleFailure => _text(
    'librarySchedule.failure',
    'Could not confirm the library update schedule. Try again.',
  );
  String get schedulePrivacy => _text(
    'librarySchedule.privacy',
    'Automatic updates are unavailable in private mode or with app lock enabled.',
  );
  String get scheduleHint => _text(
    'librarySchedule.hint',
    'Check approved sources for new chapters. Android may delay checks to save battery.',
  );
}
