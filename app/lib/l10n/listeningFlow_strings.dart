part of 'app_strings.dart';

extension ListeningFlowStrings on AppStrings {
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
  String get listeningFlowReturnToSpeech =>
      _text('listeningFlow.returnToSpeech', 'Return to spoken text');
}
