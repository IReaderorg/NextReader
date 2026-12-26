part of 'app_strings.dart';

extension ListeningFlowStrings on AppStrings {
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
