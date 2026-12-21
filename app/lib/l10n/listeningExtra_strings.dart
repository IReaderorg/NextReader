part of 'app_strings.dart';

extension ListeningExtraStrings on AppStrings {
  String get listeningPlayback => _text(
    'listeningExtra.playback',
    'Playback and highlighting',
  );
  String get listeningPreview => _text(
    'listeningExtra.preview',
    'Paragraph highlighting preview',
  );
  String get listeningSaveFailed => _text(
    'listeningExtra.saveFailed',
    'Could not save listening preferences. Try again.',
  );
  String get listeningExample => _text(
    'listeningExtra.example',
    'A soft breeze lifted the corner of the page. The room was quiet again.',
  );
  String get listeningNativeMerge => _text(
    'listeningExtra.nativeMerge',
    'Device text merging',
  );
  String get listeningRemoteMerge => _text(
    'listeningExtra.remoteMerge',
    'Server text merging',
  );
  String get listeningMergeHint => _text(
    'listeningExtra.mergeHint',
    'Choose the character limit for joining short paragraphs on the next playback. Without word timings, the entire clip is highlighted and resumes from its start.',
  );
  String get listeningCache => _text(
    'listeningExtra.cache',
    'Chapter audio cache',
  );
  String get listeningDownload => _text(
    'listeningExtra.download',
    'Download chapter audio',
  );
  String get listeningClear => _text(
    'listeningExtra.clear',
    'Clear audio cache',
  );
  String get listeningClearHint => _text(
    'listeningExtra.clearHint',
    'Remove all downloaded speech audio from this library? Books and reading positions will be kept.',
  );
  String get listeningConsent => _text(
    'listeningExtra.consent',
    'Send this chapter in short passages to the server below and store the resulting audio on this device? The server may retain the text. Cancelling leaves completed clips available for retry.',
  );
  String get listeningOffline => _text(
    'listeningExtra.offline',
    'Play cached audio only',
  );
  String get listeningOfflineHint => _text(
    'listeningExtra.offlineHint',
    'Use the same server voice and text. Playback skips merging and stops if a clip is missing. No text is sent to the voice server.',
  );
  String get listeningUnsupported => _text(
    'listeningExtra.unsupported',
    'Select a server voice and leave private reading to download audio. Device voices do not support downloads.',
  );
  String get listeningFromPlayer => _text(
    'listeningExtra.fromPlayer',
    'To download a chapter, open the player settings and select a server voice.',
  );
  String get listeningUseOffline => _text(
    'listeningExtra.useOffline',
    'Audio saved. Use offline playback',
  );
  String get listeningLimit => _text(
    'listeningExtra.limit',
    'Audio exceeds the clip or chapter limit, or the 256 MiB cache is full.',
  );
  String get listeningMissing => _text(
    'listeningExtra.missing',
    'Cached audio unavailable. Download this chapter with the current voice or turn off offline playback.',
  );
  String listeningCacheSize(int size) => _text(
    'listeningExtra.cacheSize',
    '{0} KiB stored',
    [formatNumber(size)],
  );
  String get listeningBench => _text(
    'listeningExtra.bench',
    'Voice test bench',
  );
  String get listeningReset => _text(
    'listeningExtra.reset',
    'Reset speed and pitch to 1×',
  );
  String get listeningResetRate => _text(
    'listeningExtra.resetRate',
    'Reset speed to 1×',
  );
  String get listeningKey => _text(
    'listeningExtra.key',
    'Voice server API key',
  );
  String get listeningKeyScope => _text(
    'listeningExtra.keyScope',
    'Store an optional key in the device vault for this exact HTTPS address. All OpenAI Audio profiles at this address use it. Remove it here before deleting or changing the profile.',
  );
  String get listeningKeyUnavailable => _text(
    'listeningExtra.keyUnavailable',
    'API keys require an HTTPS voice server and the Android or Windows app. Anonymous playback is still available.',
  );
  String get listeningKeyUse => _text(
    'listeningExtra.keyUse',
    'The device app includes any API key saved for this exact address.',
  );
  String get listeningKeySaved => _text(
    'listeningExtra.keySaved',
    'Key saved on this device. Tap to replace or remove.',
  );
}
