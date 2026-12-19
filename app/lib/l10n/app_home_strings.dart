part of 'app_strings.dart';

extension AppHomeStrings on AppStrings {
  String get appHomeTitle => _text('appHome.title', 'NextReader');
  String get appHomeCallback => _text('appHome.callback', 'Sign-in verified.');
  String get appHomeCallbackFailed =>
      _text('appHome.callbackFailed', 'Could not verify sign-in. Try again.');
  String get appHomeUpdateStopped =>
      _text('appHome.updateStopped', 'Update stopped');
  String get appHomeStopUpdate => _text('appHome.stopUpdate', 'Stop update');
  String get appHomeUpdateFailed => _text(
    'appHome.updateFailed',
    'Could not check your library for updates.',
  );
  String appHomeChapters(int count) => _plural(
    'appHome.chapters',
    count,
    const {'one': '{0} chapter', 'other': '{0} chapters'},
  );
  String appHomeImported(String title, int count) => _text(
    'appHome.imported',
    '“{0}” ({1}) is in your library.',
    [title, appHomeChapters(count)],
  );
  String get appHomeSummary => _text('appHome.summary', 'Summary');
  String get appHomeImportFailed => _text(
    'appHome.importFailed',
    'Couldn’t import this file. Choose a readable EPUB, UTF-8 text file, or a text-based PDF up to 32 MiB.',
  );
  String appHomeCtrl(String key) => _text('appHome.ctrl', 'Ctrl+{0}', [key]);
  String get appHomeNavigate => _text('appHome.navigate', 'Navigate');
  String get appHomeTools => _text('appHome.tools', 'Tools');
  String get appHomeStudio => _text('appHome.studio', 'Audio Studio');
  String get appHomeStudioHint =>
      _text('appHome.studioHint', 'Piper, Kokoro / OpenAI, Coqui & Gradio TTS');
  String get appHomeStorage => _text('appHome.storage', 'Storage & cleanup');
  String get appHomeStorageHint => _text(
    'appHome.storageHint',
    'Inspect offline chapters and clean read downloads',
  );
  String get appHomeTranslation =>
      _text('appHome.translation', 'Text & translation');
  String get appHomeRepositories =>
      _text('appHome.repositories', 'Repositories');
  String get appHomeShortcuts =>
      _text('appHome.shortcuts', 'Keyboard shortcuts');
  String get appHomeGold => _text('appHome.gold', 'Switch theme to Warm Gold');
  String get appHomeInk => _text('appHome.ink', 'Switch theme to E-Ink');
  String get appHomeDark => _text('appHome.dark', 'Switch theme to Dark');
  String get appHomeBook => _text('appHome.book', 'Book');
}
