part of 'app_strings.dart';

extension SpeechStrings on AppStrings {
  String get speechTranslationUnavailable => _text(
    'speech.translationUnavailable',
    'No matching saved translation for this chapter.',
  );
  String get speechOnlySavedHint => _text(
    'speech.onlySavedHint',
    'Only chapters with a saved translation in this language are available.',
  );
  String get speechLocalAutoNextHint => _text(
    'speech.localAutoNextHint',
    'Auto-next uses saved translations in this language with an offline device voice while the player is open.',
  );
  String get speechLocalAutoNextStopped => _text(
    'speech.localAutoNextStopped',
    'Auto-next stopped. Check the saved translation and offline device voice.',
  );
}
