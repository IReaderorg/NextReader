part of 'app_strings.dart';

extension VoiceLabelStrings on AppStrings {
  static final _rates = <String, NumberFormat>{};
  static final _timers = <String, NumberFormat>{};
  static final _heights = <String, NumberFormat>{};

  static NumberFormat _clock(Locale locale) => _timers.putIfAbsent(
    locale.toString(),
    () => NumberFormat('00', locale.toString()),
  );

  String readerLineHeight(double value) => _heights
      .putIfAbsent(
        locale.toString(),
        () => NumberFormat('0.00', locale.toString()),
      )
      .format(value);
  String get voiceConsent =>
      _text('voiceLabels.voiceConsent', 'Use an online voice?');
  String voiceConsentDetail(String engine) => _text(
    'voiceLabels.voiceConsentDetail',
    '{0} may send chapter text to its speech service, including later chapters. This choice applies until you switch voices.',
    [engine],
  );
  String get voiceInstallFailed => _text(
    'voiceLabels.voiceInstallFailed',
    'Open your device speech settings to install voices.',
  );
  String get voiceChooseFailed => _text(
    'voiceLabels.voiceChooseFailed',
    'Could not select this voice. Refresh and try again.',
  );
  String voiceNotInstalled(String name) =>
      _text('voiceLabels.voiceNotInstalled', '{0} · Not installed', [name]);
  String voiceOnline(String name) =>
      _text('voiceLabels.voiceOnline', '{0} · Online', [name]);
  String voiceOffline(String name) =>
      _text('voiceLabels.voiceOffline', '{0} · Offline', [name]);
  String get voiceCustomColors =>
      _text('voiceLabels.voiceCustomColors', 'Custom colors');
  String get voiceAppTheme => _text('voiceLabels.voiceAppTheme', 'App theme');
  String timerStatus(String remaining) =>
      _text('voiceLabels.timerStatus', 'Sleep Timer · {0}', [remaining]);
  String timerRange(int low, int high) => _text(
    'voiceLabels.timerRange',
    'Custom minutes · {0}–{1}',
    [formatNumber(low), formatNumber(high)],
  );
  String timerInvalid(int low, int high) => _text(
    'voiceLabels.timerInvalid',
    'Choose {0}–{1} minutes.',
    [formatNumber(low), formatNumber(high)],
  );
  String timerCountdown(int seconds) => _text(
    'voiceLabels.timerCountdown',
    '{0}:{1}',
    [formatNumber(seconds ~/ 60), _clock(locale).format(seconds % 60)],
  );
  String get commandActions => _text('voiceLabels.commandActions', 'Actions');
  String get commandHint =>
      _text('voiceLabels.commandHint', 'Jump to book, screen, or theme…');
  String commandEmpty(String query) =>
      _text('voiceLabels.commandEmpty', 'No commands match “{0}”.', [query]);
  String get shortcutPalette =>
      _text('voiceLabels.shortcutPalette', 'Open Quick Command Palette');
  String get shortcutKeyboard =>
      _text('voiceLabels.shortcutKeyboard', 'Show Keyboard Shortcuts');
  String get shortcutSelectionKeys =>
      _text('voiceLabels.shortcutSelectionKeys', 'Shift + Space');
  String get shortcutSelection => _text(
    'voiceLabels.shortcutSelection',
    'Select or deselect the focused book or chapter',
  );
  String get selectionAddItem =>
      _text('voiceLabels.selectionAddItem', 'Select item');
  String get selectionRemoveItem =>
      _text('voiceLabels.selectionRemoveItem', 'Deselect item');
  String get shortcutTabs =>
      _text('voiceLabels.shortcutTabs', 'Switch tabs (Library to More)');
  String get shortcutForward =>
      _text('voiceLabels.shortcutForward', 'Scroll or turn page forward');
  String get shortcutBackward =>
      _text('voiceLabels.shortcutBackward', 'Scroll or turn page backward');
  String get shortcutPage =>
      _text('voiceLabels.shortcutPage', 'Previous / Next chapter or page');
  String get shortcutChapter =>
      _text('voiceLabels.shortcutChapter', 'Previous / Next chapter');
  String get shortcutJump =>
      _text('voiceLabels.shortcutJump', 'Jump to start / end of chapter');
  String get shortcutForwardKeys =>
      _text('voiceLabels.shortcutForwardKeys', 'Space / PgDn / ↓');
  String get shortcutBackKeys =>
      _text('voiceLabels.shortcutBackKeys', 'PgUp / ↑');
  String get shortcutChapterKeys =>
      _text('voiceLabels.shortcutChapterKeys', '← / →');
  String get shortcutJumpKeys =>
      _text('voiceLabels.shortcutJumpKeys', 'Home / End');
  String get readerColors => _text('voiceLabels.readerColors', 'Colors');
  String get readerFonts => _text('voiceLabels.readerFonts', 'Fonts');
  String get readerPopularFonts =>
      _text('voiceLabels.readerPopularFonts', 'Popular Fonts');
  String get readerFontHint =>
      _text('voiceLabels.readerFontHint', 'Search fonts…');
  String get readerFontExample => _text(
    'voiceLabels.readerFontExample',
    'The quick brown fox jumps over the lazy dog',
  );
  String get readerPageExample => _text(
    'voiceLabels.readerPageExample',
    'The first light of the morning fell across the open page.',
  );
  String get readerTypeExample => _text('voiceLabels.readerTypeExample', 'Aa');
  String get readerSerif => _text('voiceLabels.readerSerif', 'Serif typeface');
  String get readerWakeUnsupported =>
      _text('voiceLabels.readerWakeUnsupported', 'Unavailable on this device.');
  String get readerWakeSecure => _text(
    'voiceLabels.readerWakeSecure',
    'Keeping the screen on requires HTTPS or localhost in this browser.',
  );
  String get readerWakeDenied => _text(
    'voiceLabels.readerWakeDenied',
    'Could not keep the screen on. Power or permission settings may limit it.',
  );
  String readerBrightnessHint(int minimum, int maximum, int controls) => _text(
    'voiceLabels.readerBrightnessHint',
    '{0}–{1} while reading. Below {2}, tap the center for controls at system brightness.',
    [
      readerProgressPercent(minimum),
      readerProgressPercent(maximum),
      readerProgressPercent(controls),
    ],
  );
  String get readerBrightnessUnsupported => _text(
    'voiceLabels.readerBrightnessUnsupported',
    'Available only in the Android app.',
  );
  String get readerBrightnessDenied => _text(
    'voiceLabels.readerBrightnessDenied',
    'Could not change brightness in the reader window.',
  );
  String get readerTextShadow =>
      _text('voiceLabels.readerTextShadow', 'Text shadow on all four sides');
  String get readerShadowInk => _text(
    'voiceLabels.readerShadowInk',
    'E-Ink hides text shadows. Your choice applies to other themes.',
  );
  String get readerOptionFailed => _text(
    'voiceLabels.readerOptionFailed',
    'Could not save this preference. Try again.',
  );
  String readerOptionValue(String label, String value) =>
      _text('voiceLabels.readerOptionValue', '{0} · {1}', [label, value]);
  String readerOptionSemantics(String label, String value) =>
      _text('voiceLabels.readerOptionSemantics', '{0} {1}', [label, value]);
  String get readerPresets =>
      _text('voiceLabels.readerPresets', 'Reading Presets');
  String get readerPresetFontKept => _text(
    'voiceLabels.readerPresetFontKept',
    'Presets change size and spacing. Your imported font stays active.',
  );
  String get readerMotionInk => _text(
    'voiceLabels.readerMotionInk',
    'E-Ink limits animations. Your usual setting is saved.',
  );
  String get readerMotionDevice => _text(
    'voiceLabels.readerMotionDevice',
    'Your device limits animations. Your usual setting is saved.',
  );
  String get readerMotionTransitions => _text(
    'voiceLabels.readerMotionTransitions',
    'Page transitions are off while motion is reduced.',
  );
  String get readerPresetDefault =>
      _text('voiceLabels.readerPresetDefault', 'Default');
  String get readerDefaultDetail => _text(
    'voiceLabels.readerDefaultDetail',
    'Balanced settings for everyday reading',
  );
  String get readerPresetComfort =>
      _text('voiceLabels.readerPresetComfort', 'Comfortable');
  String get readerComfortDetail => _text(
    'voiceLabels.readerComfortDetail',
    'Larger text with more spacing for relaxed reading',
  );
  String get readerPresetCompact =>
      _text('voiceLabels.readerPresetCompact', 'Compact');
  String get readerCompactDetail => _text(
    'voiceLabels.readerCompactDetail',
    'Tighter layout showing more text per screen',
  );
  String get readerInkDetail => _text(
    'voiceLabels.readerInkDetail',
    'High-contrast monochrome paper with reduced motion',
  );
  String get readerPresetNight =>
      _text('voiceLabels.readerPresetNight', 'Night Focus');
  String get readerNightDetail => _text(
    'voiceLabels.readerNightDetail',
    'Black background for reading in low light',
  );
  String get readerOled => _text('voiceLabels.readerOled', 'OLED');
  String get readerInk => _text('voiceLabels.readerInk', 'E-Ink');
  String get readerGold => _text('voiceLabels.readerGold', 'Warm Gold');
  String get readerGoldDark => _text('voiceLabels.readerGoldDark', 'Gold Dark');
  String get readerMidnight =>
      _text('voiceLabels.readerMidnight', 'Midnight Dusk');
  String get readerGreenApple =>
      _text('voiceLabels.readerGreenApple', 'Green Apple');
  String get readerStrawberry =>
      _text('voiceLabels.readerStrawberry', 'Strawberry');
  String get readerTako => _text('voiceLabels.readerTako', 'Tako');
  String readerPaperPair(String background, String text) => _text(
    'voiceLabels.readerPaperPair',
    'Background {0}, text {1}',
    [background, text],
  );
  String get readerColorCode =>
      _text('voiceLabels.readerColorCode', 'Color code (#RRGGBB)');
  String get readerTransparent =>
      _text('voiceLabels.readerTransparent', 'Transparent');
  String get noteYellow => _text('voiceLabels.noteYellow', 'Yellow');
  String get noteGreen => _text('voiceLabels.noteGreen', 'Green');
  String get noteBlue => _text('voiceLabels.noteBlue', 'Blue');
  String get notePink => _text('voiceLabels.notePink', 'Pink');
  String get notePurple => _text('voiceLabels.notePurple', 'Purple');
  String get noteOrange => _text('voiceLabels.noteOrange', 'Orange');
  String get noteAdd => _text('voiceLabels.noteAdd', 'Add note');
  String get noteEdit => _text('voiceLabels.noteEdit', 'Edit note');
  String get noteCopy => _text('voiceLabels.noteCopy', 'Copy passage');
  String get noteCopied => _text('voiceLabels.noteCopied', 'Passage copied.');
  String get noteCopyFailed =>
      _text('voiceLabels.noteCopyFailed', 'Unable to copy this passage.');
  String get noteTooLong =>
      _text('voiceLabels.noteTooLong', 'Keep your note within 16 KiB.');
  String get noteSaveFailed => _text(
    'voiceLabels.noteSaveFailed',
    'Unable to save this highlight. Reopen the original chapter and select the passage again.',
  );
  String get noteEditFailed => _text(
    'voiceLabels.noteEditFailed',
    'Unable to save. The note may have changed. Copy your draft and reopen the latest note.',
  );
  String get noteHint =>
      _text('voiceLabels.noteHint', 'Leave blank to highlight only');
  String get noteDelete =>
      _text('voiceLabels.noteDelete', 'Delete this highlight?');
  String get noteDeleteFailed => _text(
    'voiceLabels.noteDeleteFailed',
    'This note could not be deleted. Review the latest version and try again.',
  );
  String get noteDetached => _text(
    'voiceLabels.noteDetached',
    'The original passage changed. This highlight is no longer attached.',
  );
  String get noteLoadFailed =>
      _text('voiceLabels.noteLoadFailed', 'Could not load notes. Try again.');
  String get noteQueryLength => _text(
    'voiceLabels.noteQueryLength',
    'Enter a word or phrase of up to 256 bytes.',
  );
  String get noteSearchFailed => _text(
    'voiceLabels.noteSearchFailed',
    'The text may have changed. Search again from the beginning.',
  );
  String get noteEmpty => _text(
    'voiceLabels.noteEmpty',
    'Select a passage in the original text and choose {0} to highlight it.',
    [noteAdd],
  );
  String get noteSearchHint => _text(
    'voiceLabels.noteSearchHint',
    'Search the original text of downloaded chapters.',
  );
  String get noteMoreSearch => _text(
    'voiceLabels.noteMoreSearch',
    'No matches in this section. Continue to search the remaining chapters.',
  );
  String get noteWholeBook => _text('voiceLabels.noteWholeBook', 'Whole book');
  String get noteThisChapter =>
      _text('voiceLabels.noteThisChapter', 'This chapter');
  String get noteChanged => _text(
    'voiceLabels.noteChanged',
    'This passage changed. Search again in the original chapter.',
  );
  String get noteOriginal => _text(
    'voiceLabels.noteOriginal',
    'Choose “{0}” from the reader menu to highlight this chapter.',
    [showOriginal],
  );
  String get noteShorter => _text(
    'voiceLabels.noteShorter',
    'Select a shorter passage to highlight.',
  );
  String get notePassageLimit =>
      _text('voiceLabels.notePassageLimit', 'Select a passage of up to 8 KiB.');
  String get noteRetry =>
      _text('voiceLabels.noteRetry', 'Retry loading highlights');
  String get readerInfinite => _text('voiceLabels.readerInfinite', 'Infinite');
  String get readerInfiniteLabel => _text(
    'voiceLabels.readerInfiniteLabel',
    'Scroll continuously through all chapters',
  );
  String get readerStatisticsHint => _text(
    'voiceLabels.readerStatisticsHint',
    'Record reading and listening time on this device. Turning this off keeps your existing statistics.',
  );
  String get readerSeparateMargins =>
      _text('voiceLabels.readerSeparateMargins', 'Independent margins');
  String get readerLeftMargin =>
      _text('voiceLabels.readerLeftMargin', 'Left margin');
  String get readerRightMargin =>
      _text('voiceLabels.readerRightMargin', 'Right margin');
  String get readerTopMargin =>
      _text('voiceLabels.readerTopMargin', 'Top margin');
  String get readerBottomMargin =>
      _text('voiceLabels.readerBottomMargin', 'Bottom margin');
  String get readerHorizontalMargin =>
      _text('voiceLabels.readerHorizontalMargin', 'Horizontal margin');
  String get readerVerticalMargin =>
      _text('voiceLabels.readerVerticalMargin', 'Vertical margin');
  String voiceMultiplier(double value) =>
      _text('voiceLabels.voiceMultiplier', '{0}×', [
        _rates
            .putIfAbsent(
              locale.toString(),
              () => NumberFormat('0.0', locale.toString()),
            )
            .format(value),
      ]);
}
