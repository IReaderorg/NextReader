part of 'app_strings.dart';

extension SubtitleTranslationStrings on AppStrings {
  String get subtitleTranslationTitle =>
      _text('subtitleTranslation.title', 'Translate subtitles');
  String get subtitleTranslationConsent => _text(
    'subtitleTranslation.consent',
    'Allow automatic translation of this subtitle track during playback. Only subtitle text goes to the provider shown here. Video and audio stay on your device.',
  );
  String get subtitleTranslationDevice => _text(
    'subtitleTranslation.device',
    'Translate this subtitle track during playback. Subtitle text stays on this device.',
  );
  String get subtitleTranslationPrivacy => _text(
    'subtitleTranslation.privacy',
    'Unlock the reader and turn off incognito mode to translate subtitles.',
  );
}
