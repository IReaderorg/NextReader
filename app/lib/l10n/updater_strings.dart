part of 'app_strings.dart';

extension UpdaterStrings on AppStrings {
  String get updaterTitle => _text(
    'updater.updaterTitle',
    'Updater',
  );
  String get updaterConsent => _text(
    'updater.updaterConsent',
    'Check GitHub for new releases at most once a day while the app is visible. Nothing is installed automatically.',
  );
  String get updaterEnable => _text(
    'updater.updaterEnable',
    'Enable checks',
  );
  String get updaterNotifications => _text(
    'updater.updaterNotifications',
    'Show app update notifications',
  );
  String get updaterHint => _text(
    'updater.updaterHint',
    'Show a notice on the home screen. Turning this off pauses automatic checks.',
  );
  String get updaterNotes => _text(
    'updater.updaterNotes',
    'Release notes',
  );
  String get updaterSkip => _text(
    'updater.updaterSkip',
    'Skip this version',
  );
  String get updaterLater => _text(
    'updater.updaterLater',
    'Remind me in 7 days',
  );
  String get updaterSaveFailed => _text(
    'updater.updaterSaveFailed',
    'Could not save your update preference.',
  );
}
