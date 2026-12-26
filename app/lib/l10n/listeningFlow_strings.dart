part of 'app_strings.dart';

extension ListeningFlowStrings on AppStrings {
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
  String get offlineCurrentSelection =>
      _text('listeningFlow.currentSelection', 'Current selection');
  String get videoCaptionsEarlier =>
      _text('listeningFlow.captionsEarlier', 'Show captions earlier');
  String get videoCaptionsLater =>
      _text('listeningFlow.captionsLater', 'Show captions later');
  String get listeningFlowReturnToSpeech =>
      _text('listeningFlow.returnToSpeech', 'Return to spoken text');
}
