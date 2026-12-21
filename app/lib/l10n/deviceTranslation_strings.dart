part of 'app_strings.dart';

extension DeviceTranslationStrings on AppStrings {
  String get deviceTranslation => _text(
    'deviceTranslation.translation',
    'Google ML Kit (on device)',
  );
  String get deviceUnsupported => _text(
    'deviceTranslation.unsupported',
    'On-device translation requires Android.',
  );
  String get deviceLocal => _text(
    'deviceTranslation.local',
    'Translate on this Android device with installed language packs. No book text goes to an online translator. Missing models stop translation.',
  );
  String get deviceNano => _text(
    'deviceTranslation.nano',
    'Gemini Nano',
  );
  String get deviceNanoHint => _text(
    'deviceTranslation.nanoHint',
    'Use Gemini Nano on this Android device. The Nano build and compatible AICore hardware are required. No cloud fallback. Check generated translations for mistakes.',
  );
  String get deviceNanoDownload => _text(
    'deviceTranslation.nanoDownload',
    'Download Gemini Nano',
  );
  String get deviceNanoConsent => _text(
    'deviceTranslation.nanoConsent',
    'Ask Google AICore to download Gemini Nano? The download can be large, may use mobile data and can continue after you close this page. No book text is sent.',
  );
  String get deviceNanoCheck => _text(
    'deviceTranslation.nanoCheck',
    'Check Gemini Nano',
  );
  String get deviceNanoReady => _text(
    'deviceTranslation.nanoReady',
    'Gemini Nano is ready on this device.',
  );
  String get deviceNanoMissing => _text(
    'deviceTranslation.nanoMissing',
    'Download Gemini Nano in the provider settings before translating.',
  );
  String get deviceNanoUnavailable => _text(
    'deviceTranslation.nanoUnavailable',
    'Gemini Nano is unavailable. Check device compatibility, AICore updates and storage.',
  );
  String get deviceNanoBasic => _text(
    'deviceTranslation.nanoBasic',
    'This build does not include Gemini Nano. Use the Nano build on a compatible Android device, or choose Google ML Kit.',
  );
  String get deviceNanoProgress => _text(
    'deviceTranslation.nanoProgress',
    'Gemini Nano is downloading. Check again after the download finishes.',
  );
  String get deviceNanoBusy => _text(
    'deviceTranslation.nanoBusy',
    'Another Gemini Nano operation is in progress.',
  );
  String get deviceNanoManage => _text(
    'deviceTranslation.nanoManage',
    'Open the provider settings to check Gemini Nano or approve a download.',
  );
  String get devicePairHint => _text(
    'deviceTranslation.pairHint',
    'Use a two-letter language code such as en or es. Choose the source language explicitly.',
  );
  String get deviceCheck => _text(
    'deviceTranslation.check',
    'Check language packs',
  );
  String get deviceReady => _text(
    'deviceTranslation.ready',
    'Language packs are ready for offline translation.',
  );
  String get deviceMissing => _text(
    'deviceTranslation.missing',
    'Language packs are missing. Download them in the provider settings before translating.',
  );
  String get deviceInvalidPair => _text(
    'deviceTranslation.invalidPair',
    'Choose two different languages supported by ML Kit.',
  );
  String get deviceUnavailable => _text(
    'deviceTranslation.unavailable',
    'ML Kit could not prepare these languages. Check storage and connectivity before downloading again.',
  );
  String get deviceDownload => _text(
    'deviceTranslation.download',
    'Download language packs',
  );
  String deviceConsent(String source, String target) => _text(
    'deviceTranslation.consent',
    'Download missing models for {0} → {1} from Google? Google receives the requested languages and SDK connection data. No book text is sent. The download can use mobile data and continue after closing this page.',
    [source, target],
  );
  String get deviceManageHint => _text(
    'deviceTranslation.manageHint',
    'Open the provider settings to check or download language packs.',
  );
  String get deviceCatalog => _text(
    'deviceTranslation.catalog',
    'Translate the selected catalog fields on this device for up to 30 minutes. Only installed models are used.',
  );
}
