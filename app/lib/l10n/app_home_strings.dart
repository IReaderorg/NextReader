part of 'app_strings.dart';

extension AppHomeStrings on AppStrings {
  String get appHomeTitle => _text('appHome.title', 'Omnira');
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
    'Couldn’t import this book. Choose an EPUB, CBZ, supported PDF, or UTF-8 or BOM-marked UTF-16 text file.',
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
  String get appHomeComicImport => _text('appHome.comicImport', 'Import CBZ');
  String get appHomeComicHint => _text(
    'appHome.comicHint',
    'Choose a comic with JPEG, PNG or WebP pages.',
  );
  String get appHomeComicInvalid => _text(
    'appHome.comicInvalid',
    'This CBZ is damaged or contains unsafe entries. Choose another copy.',
  );
  String get appHomeComicLimit => _text(
    'appHome.comicLimit',
    'This comic exceeds the page or image limits. Try a smaller volume or lower-resolution pages.',
  );
  String get appHomeComicFormat => _text(
    'appHome.comicFormat',
    'Choose an unencrypted CBZ with still JPEG, PNG or WebP images.',
  );
  String get appHomeBookLimit => _text(
    'appHome.bookLimit',
    'Choose an EPUB or CBZ up to 128 MiB, or a PDF or text file up to 32 MiB.',
  );
  String get appHomeImportBooks =>
      _text('appHome.appHomeImportBooks', 'Import books');
  String get appHomeImportCountLimit => _text(
    'appHome.appHomeImportCountLimit',
    'Select up to 50 files at a time.',
  );
  String appHomeImportProgress(String v0, String v1) => _text(
    'appHome.appHomeImportProgress',
    'Importing file {0} of {1}',
    [v0, v1],
  );
  String get appHomeImportStopped =>
      _text('appHome.appHomeImportStopped', 'Import stopped');
  String get appHomeImportDone =>
      _text('appHome.appHomeImportDone', 'Import summary');
  String get appHomeImportStop =>
      _text('appHome.appHomeImportStop', 'Stop after this file');
  String get appHomeImportStopping =>
      _text('appHome.appHomeImportStopping', 'Finishing the current file…');
  String appHomeImportFile(String v0) =>
      _text('appHome.appHomeImportFile', 'File {0}', [v0]);
  String appHomeImportSummary(String v0, String v1, String v2) => _text(
    'appHome.appHomeImportSummary',
    'In library: {0}   Failed: {1}   Skipped: {2}',
    [v0, v1, v2],
  );
  String get appHomeImportFailedFile => _text(
    'appHome.appHomeImportFailedFile',
    'Couldn’t open this file. Check its format and access, then try again.',
  );
  String get appHomeImportConfirm => _text(
    'appHome.appHomeImportConfirm',
    'The reader was locked while the file picker was open. Add the selected files to your library now?',
  );
  String appHomeCommand(String v0) =>
      _text('appHome.appHomeCommand', '⌘{0}', [v0]);
  String get appHomeFind =>
      _text('appHome.appHomeFind', 'Search Library, Updates or History');
  String get appHomeScanUnsupported => _text(
    'appHome.appHomeScanUnsupported',
    'This page layout is unsupported. Try a searchable PDF or a CBZ with one image per page.',
  );
  String get appHomePdfProtected => _text(
    'appHome.appHomePdfProtected',
    'This PDF is protected. Choose an unencrypted copy.',
  );
  String get appHomePdfLimit => _text(
    'appHome.appHomePdfLimit',
    'This PDF exceeds the file, page or image limits. Try a smaller document or lower-resolution scans.',
  );
}
