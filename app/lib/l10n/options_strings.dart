part of 'app_strings.dart';

extension OptionsStrings on AppStrings {
  String settingsResultCount(int count) => _plural(
    'options.settingsResultCount',
    count,
    const {'one': '{0} result', 'other': '{0} results'},
  );

  String get optionsDownloadNew =>
      _text('options.downloadNew', 'Download new chapters');
  String get optionsDownloadNewHint => _text(
    'options.downloadNewHint',
    'Queue new chapters for offline reading when you update a book or the library.',
  );
  String get optionsLastUpdateTime =>
      _text('options.lastUpdateTime', 'Show last update time');
  String optionsUpdatedAt(String date, String time) =>
      _text('options.updatedAt', 'Last updated {0} at {1}', [date, time]);
  String get optionsNotificationSettings =>
      _text('options.notificationSettings', 'OS Notification Settings');
  String get optionsPreferencesNotice => _text(
    'options.preferencesNotice',
    'Preferences are saved. This build does not use them to schedule tasks, send download or chapter alerts, change playback controls or open windows automatically.',
  );
  String get optionsDownloadConnection =>
      _text('options.downloadConnection', 'Downloads can use mobile data');
  String get optionsTransferLimits => _text(
    'options.transferLimits',
    'Omnira does not check Wi-Fi, charging or battery level before downloading. Pause downloads before leaving Wi-Fi.',
  );
  String get optionsWebTransferLimits => _text(
    'options.webTransferLimits',
    'The server downloads chapters using its own connection. It does not check Wi-Fi, charging or battery level. Reading online also uses your device’s connection.',
  );
  String get optionsManualTransfers => _text(
    'options.manualTransfers',
    'Check for updates manually. Keep Omnira or its server running and resume interrupted transfers in Downloads.',
  );
  String get optionsAlertLimits => _text(
    'options.alertLimits',
    'Download and new chapter alerts are unavailable. Saved quiet hours and playback preferences do not change system notifications.',
  );
  String get optionsDownloadRunning =>
      _text('options.downloadRunning', 'Downloading chapters');
  String get optionsDownloadDone =>
      _text('options.downloadDone', 'Downloads complete');
  String get optionsProgress =>
      _text('options.progress', 'Download progress notifications');
  String get optionsProgressHint => _text(
    'options.progressHint',
    'Show chapter download progress in system notifications.',
  );
  String get optionsComplete =>
      _text('options.complete', 'Download complete alerts');
  String get optionsCompleteHint => _text(
    'options.completeHint',
    'Notify me when all queued chapters are ready to read offline.',
  );
  String get optionsPlayback =>
      _text('options.playback', 'Read-aloud controls');
  String get optionsPlaybackHint => _text(
    'options.playbackHint',
    'Use the playback notification and headset buttons to play or skip.',
  );
  String get optionsNewChapter =>
      _text('options.newChapter', 'New chapter alerts');
  String get optionsNewChapterHint => _text(
    'options.newChapterHint',
    'Notify me if a scheduled check finds new chapters.',
  );
  String optionsQuiet(String start, String end) =>
      _text('options.quiet', 'Quiet hours ({0} – {1})', [start, end]);
  String get optionsQuietHint => _text(
    'options.quietHint',
    'Skip download and library update alerts during these local hours. Work and playback continue.',
  );
  String get optionsQuietStart => _text('options.quietStart', 'Start time');
  String get optionsQuietEnd => _text('options.quietEnd', 'End time');
  String get optionsQuietAllDay => _text(
    'options.quietAllDay',
    'Matching times silence download and library update alerts all day.',
  );
  String get optionsAndroid =>
      _text('options.android', 'Open Android notification settings');
  String get optionsAndroidHint => _text(
    'options.androidHint',
    'Manage notification channels and permissions in Android.',
  );
  String get optionsAndroidFallback => _text(
    'options.androidFallback',
    'In Android settings, open Apps, select Omnira, then open Notifications.',
  );
  String get optionsBackground =>
      _text('options.background', 'Downloads and updates');
  String get optionsSchedule =>
      _text('options.schedule', 'Background download scheduling');
  String get optionsScheduleHint => _text(
    'options.scheduleHint',
    'Let Android download chapters you queue or resume, even when Omnira is closed.',
  );
  String get optionsScheduledTransfers => _text(
    'options.scheduledTransfers',
    'Pause or resume transfers in Downloads. Check for new chapters manually.',
  );
  String get optionsScheduledData => _text(
    'options.scheduledData',
    'These limits apply only to scheduled downloads. Choose Wi-Fi only to avoid mobile data. Reading online can still use mobile data.',
  );
  String get optionsScheduledAlerts =>
      _text('options.scheduledAlerts', 'Scheduled download alerts');
  String get optionsBlockedAlerts => _text(
    'options.blockedAlerts',
    'Android notifications are off. Allow them here or in Android settings.',
  );
  String get optionsRequestAlerts =>
      _text('options.requestAlerts', 'Request notification permission');
  String get optionsVerifySchedule => _text(
    'options.verifySchedule',
    'Could not confirm your download settings. Check them before resuming downloads.',
  );
  String get optionsManual => _text('options.manual', 'Manual');
  String optionsInterval(int hours) =>
      _text('options.interval', 'Every {0}h', [formatNumber(hours)]);
  String get optionsWifi =>
      _text('options.wifi', 'Background downloads on Wi-Fi only');
  String get optionsCharging =>
      _text('options.charging', 'Only while charging');
  String get optionsBattery => _text('options.battery', 'Pause on low battery');
  String get optionsResume =>
      _text('options.resume', 'Resume downloads on return');
  String get optionsResumeHint => _text(
    'options.resumeHint',
    'Continue interrupted transfers when I return to the app.',
  );
  String get optionsDesktop => _text('options.desktop', 'Device options');
  String get optionsNewWindow =>
      _text('options.newWindow', 'Open books in a new window');
  String get optionsNewWindowHint => _text(
    'options.newWindowHint',
    'Books open here by default. Use the book details menu to open a separate window or tab.',
  );
  String get optionsNewWindowMissing => _text(
    'options.newWindowMissing',
    'Available on Windows, Linux, macOS and the web.',
  );
  String get optionsUnlock =>
      _text('options.unlock', 'Unlock with this device');
  String get optionsUnlockOn =>
      _text('options.unlockOn', 'Device unlock is enabled in App Lock.');
  String get optionsUnlockOff => _text(
    'options.unlockOff',
    'To enable device unlock, open App Lock under Security & Privacy.',
  );
  String get optionsUnlockMissing =>
      _text('options.unlockMissing', 'Device unlock is unavailable here.');
  String get optionsUnlockUnknown => _text(
    'options.unlockUnknown',
    'The Android and Windows apps can use the device’s unlock prompt.',
  );
  String get optionsAbout => _text('options.about', 'About Omnira');
  String optionsVersion(String version) =>
      _text('options.version', 'Version {0} · Flutter & Rust', [version]);
  String get optionsDescription => _text(
    'options.description',
    'Read local ebooks and web novels in one library. Omnira follows the design of IReader and uses a Rust engine for storage and external sources.',
  );
  String get optionsChangelog => _text('options.changelog', 'Changelog');
  String get optionsChangelogHint => _text(
    'options.changelogHint',
    'Recent changes for readers moving from IReader',
  );
  String get optionsLicenses =>
      _text('options.licenses', 'Open-source licenses');
  String get optionsLicensesHint => _text(
    'options.licensesHint',
    'View licenses for included packages and fonts.',
  );
  String optionsRelease(String version) =>
      _text('options.release', 'v{0}', [version]);
  String get optionsMigration =>
      _text('options.migration', 'IReader Migration Preview');
  String get optionsLibraryChange => _text(
    'options.libraryChange',
    'Search and filter your local library, set up automatic categories and manage several books at once.',
  );
  String get optionsSourceChange => _text(
    'options.sourceChange',
    'Install external WebAssembly sources from a repository or file. Adjust each source, compare results and complete supported site checks.',
  );
  String get optionsHealthChange => _text(
    'options.healthChange',
    'Check chapters from the book details, copy the report and download damaged chapters again.',
  );
  String get optionsTranslationChange => _text(
    'options.translationChange',
    'Filter or replace text, build a glossary and save translations. Queue chapters for LibreTranslate, DeepL or an OpenAI-compatible service.',
  );
  String get optionsSpeechChange => _text(
    'options.speechChange',
    'Listen with Android background playback, Windows voices or speech synthesis in your browser.',
  );
  String get optionsReadingChange => _text(
    'options.readingChange',
    'Set daily, weekly and monthly goals. Track reading streaks and badges, and style saved quotes.',
  );
  String get optionsBackupChange => _text(
    'options.backupChange',
    'Lock the app or restrict adult content. Restore an Omnira .nrb archive or an older IReader backup.',
  );
  String get optionsAddQuestion =>
      _text('options.addQuestion', 'How do I add novel sources?');
  String get optionsAddAnswer => _text(
    'options.addAnswer',
    'Omnira has no built-in sources. In Sources, add an HTTPS repository index (index.json) or install a compiled .wasm file. Before installing, check the SHA-256 digest and review which sites the source can contact.',
  );
  String get optionsVerifyQuestion => _text(
    'options.verifyQuestion',
    'What if a site asks me to verify in a browser?',
  );
  String get optionsVerifyAnswer => _text(
    'options.verifyAnswer',
    'Complete the check in the verification window, then retry if needed. This window is available in supported Windows and Android apps. A browser connected to a headless server cannot open it.',
  );
  String get optionsRestoreQuestion =>
      _text('options.restoreQuestion', 'How do I move my IReader library?');
  String get optionsRestoreAnswer => _text(
    'options.restoreAnswer',
    'Under More, open Backup and restore. Choose Restore backup and select your IReader backup or Omnira .nrb file. Review the preview before applying. Older plugins are never run during import.',
  );
  String get optionsTranslateQuestion => _text(
    'options.translateQuestion',
    'How can I filter and translate chapters?',
  );
  String get optionsTranslateAnswer => _text(
    'options.translateAnswer',
    'Open Text & translation under More to filter lines, replace text and add glossary terms. Choose a translation service and review the destination before confirming. Only approved text is sent. The translation key is not saved.',
  );
  String get optionsListenQuestion =>
      _text('options.listenQuestion', 'How do I listen to a book?');
  String get optionsListenAnswer => _text(
    'options.listenAnswer',
    'Tap the headphones in the reader to choose a voice, adjust speed or set a sleep timer. The web version uses your browser’s voices, so keep the tab open. Some voices need a network connection.',
  );
  String get optionsStorageQuestion => _text(
    'options.storageQuestion',
    'Where does Omnira keep my data on Windows?',
  );
  String get optionsStorageAnswer => _text(
    'options.storageAnswer',
    'Omnira keeps your library in the existing NextReader data folder. Windows protects the app’s credential vault with DPAPI for your user account. Exported .nrb backups are unencrypted and may include private notes. Keep them somewhere safe.',
  );
  String get optionsTour =>
      _text('options.tour', 'Interactive Quick-Start Guide');
  String get optionsTourHint => _text(
    'options.tourHint',
    'Explore the library, sources, reader and audio in four steps.',
  );
  String get optionsGuide => _text('options.guide', 'Quick-Start Guide');
  String optionsStep(int current, int total) => _text(
    'options.step',
    'Step {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String get optionsPrevious => _text('options.previous', 'Previous');
  String get optionsLibraryTitle =>
      _text('options.libraryTitle', 'Organize your Library');
  String get optionsLibrarySummary => _text(
    'options.librarySummary',
    'Keep local books and comics alongside titles linked to online sources.',
  );
  String get optionsDisplayTip => _text(
    'options.displayTip',
    'Open the library display options to choose a list, a grid or a shelf of covers.',
  );
  String get optionsCategoryTip => _text(
    'options.categoryTip',
    'Add category rules to group books by author, favorites, downloads or reading status.',
  );
  String get optionsTrustTip => _text(
    'options.trustTip',
    'In Sources, check the SHA-256 digest and approve only the sites you trust before installing.',
  );
  String get optionsVerificationTip => _text(
    'options.verificationTip',
    'If a site asks you to verify, complete the check in the window that opens.',
  );
  String get optionsReaderTitle =>
      _text('options.readerTitle', 'Reading and translation');
  String get optionsReaderSummary => _text(
    'options.readerSummary',
    'Choose a reading palette and font, then decide how to display translations.',
  );
  String get optionsReaderTip => _text(
    'options.readerTip',
    'Try the e-ink preset in reader settings. Use bilingual mode to read a translation alongside the original.',
  );
  String get optionsGlossaryTip => _text(
    'options.glossaryTip',
    'Filter unwanted lines and add terms to your glossary before queuing chapters for translation.',
  );
  String get optionsAudioTitle =>
      _text('options.audioTitle', 'Listening and backups');
  String get optionsAudioSummary => _text(
    'options.audioSummary',
    'Listen with a device voice or an approved speech server. Save a backup to keep a copy of your progress.',
  );
  String get optionsAudioTip => _text(
    'options.audioTip',
    'Tap the headphones in the reader to adjust playback speed or set a sleep timer.',
  );
  String get optionsBackupTip => _text(
    'options.backupTip',
    'Open Backup and restore under More to export a .nrb file. Keep this unencrypted copy private.',
  );
  String get optionsPerformance => _text('options.performance', 'Performance');
  String get optionsPerformanceHint =>
      _text('options.performanceHint', 'Animations, cover memory and feedback');
  String get optionsMaxPerformance =>
      _text('options.maxPerformance', 'Max performance mode');
  String get optionsMaxPerformanceHint => _text(
    'options.maxPerformanceHint',
    'Disable animations and visual effects for faster rendering on older devices.',
  );
  String get optionsThumbnailQuality =>
      _text('options.thumbnailQuality', 'Thumbnail quality');
  String get optionsThumbnailQualityHint => _text(
    'options.thumbnailQualityHint',
    'Higher quality looks sharper but uses more memory.',
  );
  String get optionsThumbnailLow =>
      _text('options.thumbnailLow', 'Low (128 px)');
  String get optionsThumbnailMedium =>
      _text('options.thumbnailMedium', 'Medium (256 px)');
  String get optionsThumbnailHigh =>
      _text('options.thumbnailHigh', 'High (384 px)');
  String get optionsThumbnailUltra =>
      _text('options.thumbnailUltra', 'Ultra (512 px)');
  String get optionsDisableHaptics =>
      _text('options.disableHaptics', 'Disable haptic feedback');
  String get optionsDisableHapticsHint => _text(
    'options.disableHapticsHint',
    'Turn off vibration feedback for interactions.',
  );
  String get optionsDisableLoadingAnimations =>
      _text('options.disableLoadingAnimations', 'Disable loading animations');
  String get optionsDisableLoadingAnimationsHint => _text(
    'options.disableLoadingAnimationsHint',
    'Use static progress indicators instead of animated spinners.',
  );
  String get optionsShowMira => _text('options.showMira', 'Show Mira');
  String get optionsShowMiraHint => _text(
    'options.showMiraHint',
    'Show the little owl in illustrations and celebrations.',
  );
  String get optionsNovelInfo => _text('options.novelInfo', 'Novel details');
  String get optionsHideBackdrop =>
      _text('options.hideBackdrop', 'Hide backdrop');
  String get optionsHideBackdropHint => _text(
    'options.hideBackdropHint',
    'Hide blurred cover backgrounds on book details for a cleaner look and faster rendering.',
  );
  String get optionsUseFloatingReadButton =>
      _text('options.useFloatingReadButton', 'Floating read button');
  String get optionsUseFloatingReadButtonHint => _text(
    'options.useFloatingReadButtonHint',
    'Show a floating button instead of an inline read button on book details.',
  );
  String get optionsRelativeTimestamps =>
      _text('options.relativeTimestamps', 'Relative timestamps');
  String get optionsRelativeTimeOff => _text('options.relativeTimeOff', 'Off');
  String get optionsRelativeTimeShort =>
      _text('options.relativeTimeShort', 'Short');
  String get optionsRelativeTimeLong =>
      _text('options.relativeTimeLong', 'Long');
  String optionsDaysAgo(int count) => _plural('options.daysAgo', count, const {
    'one': '{0} day ago',
    'other': '{0} days ago',
  });
  String get optionsTrueBlack =>
      _text('options.trueBlack', 'Use True Black (AMOLED)');
  String get optionsTrueBlackHint => _text(
    'options.trueBlackHint',
    'Pure black backgrounds in dark themes to save power on OLED screens.',
  );
  String get optionsAccentColor => _text('options.accentColor', 'Accent color');
  String get optionsAccentDefault => _text('options.accentDefault', 'Default');
  String get optionsAccentCustomHex =>
      _text('options.accentCustomHex', 'Custom hex');
  String get optionsAccentHexHint =>
      _text('options.accentHexHint', 'Enter a color such as #C8941E');
  String get optionsAccentHexInvalid => _text(
    'options.accentHexInvalid',
    'Enter a valid 6-digit hex color (e.g. #0057CE).',
  );
  String get optionsThemeManagement =>
      _text('options.themeManagement', 'Theme management');
  String get optionsExportTheme => _text('options.exportTheme', 'Export theme');
  String get optionsImportTheme => _text('options.importTheme', 'Import theme');
  String get optionsImportThemeHint =>
      _text('options.importThemeHint', 'Paste an exported theme JSON payload');
  String get optionsThemeExported =>
      _text('options.themeExported', 'Theme JSON copied to clipboard.');
  String get optionsThemeImported =>
      _text('options.themeImported', 'Theme imported.');
  String get optionsThemeInvalid => _text(
    'options.themeInvalid',
    'Invalid theme JSON. Your current theme was not changed.',
  );
  String get optionsConfirmExit => _text('options.confirmExit', 'Confirm exit');
  String get optionsConfirmExitHint => _text(
    'options.confirmExitHint',
    'Require pressing Back twice to leave the app.',
  );
  String get optionsConfirmExitPrompt =>
      _text('options.confirmExitPrompt', 'Press Back again to exit.');
  String get optionsLetterSpacing =>
      _text('options.letterSpacing', 'Letter spacing');
  String get optionsReadingSpeed =>
      _text('options.readingSpeed', 'Reading speed');
  String optionsWpmValue(int wpm) =>
      _text('options.wpmValue', '{0} WPM', [formatNumber(wpm)]);
  String optionsReadingMinutes(int minutes) =>
      _text('options.readingMinutes', '~{0} min', [formatNumber(minutes)]);
  String get optionsSavedThemes => _text('options.savedThemes', 'Saved themes');
  String get optionsSaveTheme => _text('options.saveTheme', 'Save theme');
  String get optionsSaveThemeHint =>
      _text('options.saveThemeHint', 'Theme name (e.g. Warm Dusk)');
  String optionsThemeSaved(String name) =>
      _text('options.themeSaved', 'Saved theme “{0}”.', [name]);
  String optionsThemeApplied(String name) =>
      _text('options.themeApplied', 'Applied theme “{0}”.', [name]);
  String get optionsBackupAllThemes =>
      _text('options.backupAllThemes', 'Backup all');
  String get optionsThemesBackedUp => _text(
    'options.themesBackedUp',
    'Saved themes bundle copied to clipboard.',
  );
  String get optionsScrollbarWidth =>
      _text('options.scrollbarWidth', 'Scrollbar width');
  String get optionsScrollbarPadding =>
      _text('options.scrollbarPadding', 'Scrollbar padding');
  String get optionsBuildType => _text('options.buildType', 'Build type');
  String get optionsBuildRelease => _text('options.buildRelease', 'Release');
  String get optionsBuildProfile => _text('options.buildProfile', 'Profile');
  String get optionsBuildDebug => _text('options.buildDebug', 'Debug');
  String get optionsCopyVersionInfo =>
      _text('options.copyVersionInfo', 'Copy version info');
  String get optionsVersionCopied =>
      _text('options.versionCopied', 'Version info copied to clipboard.');
  String get optionsAutoScrollSpeed =>
      _text('options.autoScrollSpeed', 'Auto-scroll speed');
  String get optionsAutoScrollInterval =>
      _text('options.autoScrollInterval', 'Auto-scroll interval');
  String optionsMsValue(int ms) =>
      _text('options.msValue', '{0} ms', [formatNumber(ms)]);
  String get optionsBilingualLayout =>
      _text('options.bilingualLayout', 'Bilingual layout');
  String get optionsBilingualInterleaved =>
      _text('options.bilingualInterleaved', 'Interleaved');
  String get optionsBilingualSideBySide =>
      _text('options.bilingualSideBySide', 'Side-by-side');
  String get readerSaveQuote => _text('options.saveQuote', 'Save quote');
  String get readerLavender => _text('options.readerLavender', 'Lavender');
  String get readerTealTurquoise =>
      _text('options.readerTealTurquoise', 'Teal & Turquoise');
  String get readerYotsuba => _text('options.readerYotsuba', 'Yotsuba');
  String get readerTidalWave => _text('options.readerTidalWave', 'Tidal Wave');
  String get readerYinYang => _text('options.readerYinYang', 'Yin & Yang');
  String get readerYinYangDark =>
      _text('options.readerYinYangDark', 'Yin & Yang Dark');
  String get readerNord => _text('options.readerNord', 'Nord');
  String get readerCatppuccin =>
      _text('options.readerCatppuccin', 'Catppuccin');
  String get optionsThemeFilterAll => _text('options.themeFilterAll', 'All');
  String get optionsThemeFilterLight =>
      _text('options.themeFilterLight', 'Light');
  String get optionsThemeFilterDark => _text('options.themeFilterDark', 'Dark');
  String get optionsSecondaryColor =>
      _text('options.secondaryColor', 'Secondary color');
  String get optionsPreloadNextChapter =>
      _text('options.preloadNextChapter', 'Preload next chapter');
  String get optionsPreloadNextChapterHint => _text(
    'options.preloadNextChapterHint',
    'Prepare the next offline chapter in memory for faster page turns.',
  );
  String get optionsLibraryFab =>
      _text('options.libraryFab', 'Floating resume button');
  String get optionsLibraryFabHint => _text(
    'options.libraryFabHint',
    'Show a floating button in Library to resume your last read book.',
  );
  String downloadNextCount(int count) => _plural(
    'options.downloadNextCount',
    count,
    const {'one': 'Next {0} chapter', 'other': 'Next {0} chapters'},
  );
  String get bookJumpFirstUnread =>
      _text('options.jumpFirstUnread', 'Jump to first unread');
  String get insightDailyAverage =>
      _text('options.dailyAverage', 'Daily average');
  String get insightPreferredSpeed =>
      _text('options.preferredReadingSpeed', 'Preferred reading speed');
  String get optionsParityChange => _text(
    'options.parityChange',
    'AMOLED true black, 20 themes, saved theme bundles, auto-scroll & scrollbar controls, bilingual side-by-side mode, Date Fetched chapter sorting and older-device performance controls.',
  );
}
