part of 'app_strings.dart';

extension ListeningFlowStrings on AppStrings {
  String get listeningVideoSpeedUnavailable => _text(
    'listeningFlow.videoSpeedUnavailable',
    'This playback speed is unavailable for this media.',
  );
  String get listeningCacheTransferFinished => _text(
    'listeningFlow.cacheTransferFinished',
    'Download finished. Offline playback stops if a clip is missing.',
  );
  String get listeningShelfSeason =>
      _text('listeningFlow.shelfSeason', 'Season');
  String get listeningShelfEdition =>
      _text('listeningFlow.shelfEdition', 'Edition');
  String get listeningCaptionLarge =>
      _text('listeningFlow.captionLarge', 'Large');
  String get listeningCaptionExtraLarge =>
      _text('listeningFlow.captionExtraLarge', 'Extra large');
  String get listeningCaptionBlack =>
      _text('listeningFlow.captionBlack', 'Solid black');
  String get listeningCaptionYellow =>
      _text('listeningFlow.captionYellow', 'Yellow on black');
  String get listeningCaptionSample =>
      _text('listeningFlow.captionSample', 'The train is almost here.');
  String get listeningCaptionScope => _text(
    'listeningFlow.captionScope',
    'Applies to this player session. Your device may use its own subtitle style in full screen.',
  );
  String get listeningAuditionHint => _text(
    'listeningFlow.auditionHint',
    'Press Play to preview your sample. Select a voice by name to change your reading voice.',
  );
  String listeningPreviewNamedVoice(String name) => _text(
    'listeningFlow.previewNamedVoice',
    'Preview {0}',
    ['\u2068$name\u2069'],
  );
  String get listeningAuditionConsent => _text(
    'listeningFlow.auditionConsent',
    'Play this sample with the online voice? Its speech service may receive and keep this text. Your reading voice stays the same.',
  );
  String get listeningAuditionLength => _text(
    'listeningFlow.auditionLength',
    'Enter a sample of 1 to 500 characters in Audio Studio. Some symbols count as two.',
  );
  String get listeningFlowCompare =>
      _text('listeningFlow.compare', 'Compare voices');
  String get listeningFlowPreviewVoice =>
      _text('listeningFlow.previewVoice', 'Preview only');
  String get listeningFlowPreviewHint => _text(
    'listeningFlow.previewHint',
    'Choose a voice to test with your sample. Your reading engine stays the same.',
  );
  String listeningFlowApplyVoice(String name) => _text(
    'listeningFlow.applyVoice',
    'Use {0} as your reading voice? This changes the voice for future playback.',
    ['\u2068$name\u2069'],
  );
  String get listeningFlowVoiceSelectionHint => _text(
    'listeningFlow.voiceSelectionHint',
    'Selecting a voice changes future playback. You can listen to it in Audio Studio.',
  );
  String get listeningChooseSaved =>
      _text('listeningFlow.chooseSaved', 'Choose another download');
  String get listeningLastPlayed =>
      _text('listeningFlow.lastPlayed', 'Last played');
  String get listeningNoOtherSaved => _text(
    'listeningFlow.noOtherSaved',
    'No other downloaded files are ready to play.',
  );
  String get listeningUpcoming =>
      _text('listeningFlow.upcoming', 'Audio for upcoming chapters');
  String get listeningReviewUpcoming =>
      _text('listeningFlow.reviewUpcoming', 'Review selected chapters');
  String get listeningReviewRetry =>
      _text('listeningFlow.reviewRetry', 'Review and retry');
  String get listeningUpcomingConsent => _text(
    'listeningFlow.upcomingConsent',
    'Send the selected chapters in short passages to this voice server and save the audio on this device? The server may retain the text. Keep this screen open. If you leave or cancel, saved clips remain available.',
  );
  String get listeningPlayFromHere =>
      _text('listeningFlow.playFromHere', 'Play from here');
  String get listeningReplaceCurrent => _text(
    'listeningFlow.replaceCurrent',
    'Playing from here will replace the current listening session.',
  );
  String get listeningPreviousEpisode =>
      _text('listeningFlow.previousEpisode', 'Previous episode');
  String get listeningNextEpisode =>
      _text('listeningFlow.nextEpisode', 'Next episode');
  String get personalCaptionsOriginalOnly => _text(
    'listeningFlow.originalOnly',
    'The translation is incomplete. Only subtitles and timing will be saved.',
  );
  String get personalCaptionsSelectionChanged => _text(
    'listeningFlow.selectionChanged',
    'The selection changed. Review it before saving again.',
  );
  String get listeningCaptionReplacementFailed => _text(
    'listeningFlow.replacementFailed',
    'The new translation could not be applied. Your previous subtitles are still available.',
  );
  String listeningCaptionProgress(String target, String percent) => _text(
    'listeningFlow.captionProgress',
    'Translating to {0} · {1}%',
    [target, percent],
  );
  String listeningRevertCaptions(String target) => _text(
    'listeningFlow.revertCaptions',
    'Restore previous translation ({0})',
    [target],
  );
  String get listeningReadFromHere =>
      _text('listeningFlow.readFromHere', 'Read from here');
  String get listeningTimerExpired =>
      _text('listeningFlow.timerExpired', 'Timer ended');
  String get listeningStopAtChapterEnd => _text(
    'listeningFlow.stopAtChapterEnd',
    'Playback stops at the end of this chapter.',
  );
  String get listeningStopThisChapter => _text(
    'listeningFlow.stopThisChapter',
    'Stop at the end of this chapter',
  );
  String get listeningStopThisChapterHint => _text(
    'listeningFlow.stopThisChapterHint',
    'This session only. Auto-next and the minutes timer stay unchanged.',
  );
  String listeningChapterStopStatus(String timer) => _text(
    'listeningFlow.chapterStopStatus',
    '{0} · Stop at chapter end is on',
    [timer],
  );
  String get offlineCurrentSelection =>
      _text('listeningFlow.currentSelection', 'Current selection');
  String get videoCaptionsEarlier =>
      _text('listeningFlow.captionsEarlier', 'Show captions earlier');
  String get videoCaptionsLater =>
      _text('listeningFlow.captionsLater', 'Show captions later');
  String get listeningCacheReady => _text(
    'listeningFlow.cacheReady',
    'Ready offline with this voice',
  );
  String get listeningCacheIncomplete => _text(
    'listeningFlow.cacheIncomplete',
    'Download the missing clips to finish this chapter offline.',
  );
  String get listeningCacheUnknown => _text(
    'listeningFlow.cacheUnknown',
    'Offline availability cannot be confirmed for this chapter.',
  );
  String get listeningCacheReadOnly => _text(
    'listeningFlow.cacheReadOnly',
    'You can check saved audio during playback. Stop playback to make changes.',
  );
  String get listeningCacheScope => _text(
    'listeningFlow.cacheScope',
    'All books and voices',
  );
  String get listeningCacheSelectionChanged => _text(
    'listeningFlow.cacheSelectionChanged',
    'The listening selection changed. Reopen the cache from the player.',
  );
  String listeningCacheReadyCount(int ready, int checked) => _text(
    'listeningFlow.cacheReadyCount',
    'Ready offline · {0} of {1} chapters checked',
    [formatNumber(ready), formatNumber(checked)],
  );
  String listeningCacheSelected(int count) => _text(
    'listeningFlow.cacheSelected',
    'Chapters selected · {0}',
    [formatNumber(count)],
  );
  String listeningCacheTransfer(int done, int total) => _text(
    'listeningFlow.cacheTransfer',
    '{0} of {1} clips downloaded in this attempt',
    [formatNumber(done), formatNumber(total)],
  );
  String get listeningPauseCaptions => _text(
    'listeningFlow.pauseCaptions',
    'Pause translation',
  );
  String get listeningResumeCaptions => _text(
    'listeningFlow.resumeCaptions',
    'Review and translate missing lines',
  );
  String get listeningShowPartialCaptions => _text(
    'listeningFlow.showPartialCaptions',
    'Show available lines and use originals for the rest',
  );
  String get listeningApplyCaptions => _text(
    'listeningFlow.applyCaptions',
    'Apply completed translation',
  );
  String get listeningCaptionReviewChanged => _text(
    'listeningFlow.captionReviewChanged',
    'The translation language or settings changed. Review the new settings to start a separate translation.',
  );
  String listeningCaptionCount(String target, int done, int total) => _text(
    'listeningFlow.captionCount',
    '{0} · {1} of {2} lines translated',
    ['\u2068$target\u2069', formatNumber(done), formatNumber(total)],
  );
  String get listeningFindEdition => _text(
    'listeningFlow.findEdition',
    'Search by server, language, quality or codec',
  );
  String listeningEditionCount(int shown, int total) => _text(
    'listeningFlow.editionCount',
    'Showing {0} of {1} options',
    [formatNumber(shown), formatNumber(total)],
  );
  String get listeningLocalMedia => _text(
    'listeningFlow.localMedia',
    'Play audio and video from this device',
  );
  String get listeningLocalPrivate => _text(
    'listeningFlow.localPrivate',
    'Choose one or more files for your playlist. Your files stay on this device.',
  );
  String get listeningChooseFiles => _text(
    'listeningFlow.chooseFiles',
    'Choose files',
  );
  String get listeningPreviousFile => _text(
    'listeningFlow.previousFile',
    'Previous file',
  );
  String get listeningNextFile => _text(
    'listeningFlow.nextFile',
    'Next file',
  );
  String get listeningQueueSearch => _text(
    'listeningFlow.queueSearch',
    'Find a file in this playlist',
  );
  String get listeningQueueMoveNext => _text(
    'listeningFlow.queueMoveNext',
    'Move after current file',
  );
  String get listeningQueueNext => _text(
    'listeningFlow.queueNext',
    'Up next',
  );
  String get listeningQueuePlaying => _text(
    'listeningFlow.queuePlaying',
    'Current file',
  );
  String listeningUnavailableChapter(String title) => _text(
    'listeningFlow.unavailableChapter',
    '{0} is unavailable. Open the chapter list.',
    ['\u2068$title\u2069'],
  );
  String get listeningAlignCue => _text(
    'listeningFlow.alignCue',
    'Align this subtitle’s start with the current playback position',
  );
  String get listeningAlignmentRange => _text(
    'listeningFlow.alignmentRange',
    'Choose a subtitle that starts within 5 seconds of the current playback position.',
  );
  String get listeningAlignmentFailed => _text(
    'listeningFlow.alignmentFailed',
    'Could not change subtitle timing.',
  );
  String get listeningCaptionSaveDefault => _text(
    'listeningFlow.captionSaveDefault',
    'Save as default',
  );
  String get listeningCaptionUseSystem => _text(
    'listeningFlow.captionUseSystem',
    'Use system defaults',
  );
  String get listeningCaptionDefaultsSaved => _text(
    'listeningFlow.captionDefaultsSaved',
    'Subtitle defaults saved.',
  );
  String get listeningCaptionDefaultsFailed => _text(
    'listeningFlow.captionDefaultsFailed',
    'Couldn’t save subtitle defaults.',
  );
  String get listeningCaptionDefaultScope => _text(
    'listeningFlow.captionDefaultScope',
    'Save the size and contrast for future videos. Using system defaults clears the saved style. Your device may use its own style in full screen.',
  );
  String get listeningFindSpoken => _text(
    'listeningFlow.findSpoken',
    'Find in spoken text',
  );
  String get listeningFindHint => _text(
    'listeningFlow.findHint',
    'Select a match to move the listening position.',
  );
  String get listeningFindUnavailable => _text(
    'listeningFlow.findUnavailable',
    'Search is unavailable here. Update the app or server and try again.',
  );
  String get listeningFindFailed => _text(
    'listeningFlow.findFailed',
    'Couldn’t search this text. Try again.',
  );
  String get listeningSkipIntro =>
      _text('listeningFlow.skipIntro', 'Skip intro');
  String get listeningSkipRecap =>
      _text('listeningFlow.skipRecap', 'Skip recap');
  String get listeningSkipOutro =>
      _text('listeningFlow.skipOutro', 'Skip credits');
  String get listeningPlayerTimerScope => _text(
    'listeningFlow.playerTimerScope',
    'Pauses this player only. It can’t stop casting or playback in another app.',
  );
  String get listeningPlayerPauseUnconfirmed => _text(
    'listeningFlow.playerPauseUnconfirmed',
    'The sleep timer ended. The player couldn’t confirm the pause. Check playback.',
  );
  String get listeningPlayerTimerFailed => _text(
    'listeningFlow.playerTimerFailed',
    'Couldn’t update the sleep timer. Check playback.',
  );
  String get listeningProfileSearch =>
      _text('listeningFlow.profileSearch', 'Search voice profiles');
  String get listeningSavedProfiles =>
      _text('listeningFlow.savedProfiles', 'Saved voice profiles');
  String get listeningNoProfiles => _text(
    'listeningFlow.noProfiles',
    'No saved voice profiles yet. Add one in Audio Studio.',
  );
  String get listeningProfileSession => _text(
    'listeningFlow.profileSession',
    'Use this saved voice for this listening session? Your default voice will stay the same.',
  );
  String get listeningRepeatStart =>
      _text('listeningFlow.repeatStart', 'Set repeat start (A)');
  String get listeningRepeatEnd =>
      _text('listeningFlow.repeatEnd', 'Set repeat end (B)');
  String get listeningRepeatClear =>
      _text('listeningFlow.repeatClear', 'Clear repeat section');
  String get listeningRepeatHint => _text(
    'listeningFlow.repeatHint',
    'Choose an end at least one second after the start, before playback ends.',
  );
  String get listeningRepeatActive =>
      _text('listeningFlow.repeatActive', 'Repeating section');
  String get listeningAutoPlay =>
      _text('listeningFlow.autoPlay', 'Play when opening the player');
  String get listeningAutoPlayHint => _text(
    'listeningFlow.autoPlayHint',
    'Start with an offline device voice when you tap Listen in the reader. Saved positions for this book and incognito mode keep playback manual.',
  );
  String get listeningQueuePlayFromStart =>
      _text('listeningFlow.queuePlayFromStart', 'Play from beginning');
  String get listeningPauseLineFollow =>
      _text('listeningFlow.pauseLineFollow', 'Pause transcript following');
  String listeningRestoreRate(String rate) => _text(
    'listeningFlow.restoreRate',
    'Return to {0} speed',
    ['\u2066$rate\u2069'],
  );
  String get listeningCopyOriginal =>
      _text('listeningFlow.copyOriginal', 'Copy original');
  String get listeningCopyTranslation =>
      _text('listeningFlow.copyTranslation', 'Copy translation');
  String get listeningCopyBoth =>
      _text('listeningFlow.copyBoth', 'Copy both');
  String get listeningLineActions =>
      _text('listeningFlow.lineActions', 'Transcript line actions');
  String get listeningSelectPartialAudio => _text(
    'listeningFlow.selectPartialAudio',
    'Select only partly downloaded chapters',
  );
  String get listeningDelayMilliseconds =>
      _text('listeningFlow.delayMilliseconds', 'Milliseconds');
  String listeningDelayEarlier(int millis) => _text(
    'listeningFlow.delayEarlier',
    '{0} ms earlier',
    ['\u2066${formatNumber(millis)}\u2069'],
  );
  String listeningDelayLater(int millis) => _text(
    'listeningFlow.delayLater',
    '{0} ms later',
    ['\u2066${formatNumber(millis)}\u2069'],
  );
  String get listeningGoToTime =>
      _text('listeningFlow.goToTime', 'Go to time');
  String get listeningTimeHours => _text('listeningFlow.timeHours', 'Hours');
  String get listeningTimeMinutes =>
      _text('listeningFlow.timeMinutes', 'Minutes');
  String get listeningTimeSeconds =>
      _text('listeningFlow.timeSeconds', 'Seconds');
  String listeningTimeDuration(String time) => _text(
    'listeningFlow.timeDuration',
    'Duration: {0}',
    ['\u2066$time\u2069'],
  );
  String get listeningTimeUnavailable => _text(
    'listeningFlow.timeUnavailable',
    'The duration is unavailable. Try again when the file has loaded.',
  );
  String listeningTimeRange(String time) => _text(
    'listeningFlow.timeRange',
    'Enter a time from {0} to {1}.',
    [
      '\u2066${formatNumber(0)}:${formatNumber(0)}${formatNumber(0)}\u2069',
      '\u2066$time\u2069',
    ],
  );
  String listeningUpcomingRange(int first, int last) => first == last
      ? _text(
          'listeningFlow.upcomingSingle',
          'Chapter {0}',
          ['\u2066${formatNumber(first)}\u2069'],
        )
      : _text(
          'listeningFlow.upcomingRange',
          'Chapters {0}–{1}',
          ['\u2066${formatNumber(first)}', '${formatNumber(last)}\u2069'],
        );
  String get listeningPreviousGroup =>
      _text('listeningFlow.previousGroup', 'Previous group');
  String get listeningNextGroup =>
      _text('listeningFlow.nextGroup', 'Next group');
  String get listeningUpcomingScope => _text(
    'listeningFlow.upcomingScope',
    'Up to five chapters are shown at a time. Audio is checked only for locally available text in the selected edition and voice.',
  );
  String get listeningSelectMissingAudio => _text(
    'listeningFlow.selectMissingAudio',
    'Select chapters with no saved clips',
  );
  String get listeningSelectIncompleteAudio => _text(
    'listeningFlow.selectIncompleteAudio',
    'Select all incomplete chapters',
  );
  String get listeningFlowReturnToSpeech =>
      _text('listeningFlow.returnToSpeech', 'Return to spoken text');
}
