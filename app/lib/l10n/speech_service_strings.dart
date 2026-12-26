part of 'app_strings.dart';

extension SpeechServiceStrings on AppStrings {
  String get speechAgeAll => _text('speechService.ageAll', 'All clips');
  String get speechAgeFilter =>
      _text('speechService.ageFilter', 'Minimum file age');
  String get speechAgeBasis => _text(
    'speechService.ageBasis',
    'Age counts full days since the WAV file was last modified. Listening doesn’t reset the count.',
  );
  String speechAgeMatches(int clips, int bytes) => _text(
    'speechService.ageMatches',
    'Matching clips · {0}\nSize · {1} B',
    [formatNumber(clips), formatNumber(bytes)],
  );
  String speechAgeRemove(int days) => _text(
    'speechService.ageRemove',
    'Remove clips aged {0} or more',
    [ReadingInsightsStrings(this).insightDays(days)],
  );
  String get speechAgeKeep => _text(
    'speechService.ageKeep',
    'Only matching clips will be removed. Newer clips, books and reading positions will be kept.',
  );
  String get speechAgePrivate => _text(
    'speechService.agePrivate',
    'Exit incognito mode to review clips by age.',
  );
  String get speechAgeUpgrade => _text(
    'speechService.ageUpgrade',
    'Update the Omnira server to review and remove clips by age.',
  );

  String get speechFollow =>
      _text('speechService.followSpeech', 'Follow speech');
  String get speechFollowHint => _text(
    'speechService.followSpeechHint',
    'Keep the spoken passage in view during playback.',
  );
  String get speechStudio =>
      _text('speechService.studio', 'Audio & Voice Studio');
  String get speechCoqui => _text('speechService.coqui', 'Coqui');
  String get speechGradio => _text('speechService.gradio', 'Gradio');
  String get speechPiper => _text('speechService.piper', 'Piper');
  String get speechOpenai => _text('speechService.openai', 'Kokoro / OpenAI');
  String get speechLocalKokoro =>
      _text('speechService.localKokoro', 'Kokoro Local');
  String get speechLocalPiper =>
      _text('speechService.localPiper', 'Piper Local');
  String get speechLocalCoqui =>
      _text('speechService.localCoqui', 'Coqui Local');
  String get speechLocalGradio =>
      _text('speechService.localGradio', 'Gradio TTS');
  String get speechDefaultVoice =>
      _text('speechService.defaultVoice', 'System Default');
  String get speechSystemTts => _text('speechService.systemTts', 'System TTS');
  String get speechSystemHint => _text(
    'speechService.systemHint',
    'Use voices available on this device or browser.',
  );
  String get speechEngines => _text('speechService.engines', 'Voice engines');
  String get speechAdd => _text('speechService.add', 'Add neural engine');
  String get speechAddEngine =>
      _text('speechService.addEngine', 'Add neural TTS engine');
  String get speechEditEngine =>
      _text('speechService.editEngine', 'Edit voice engine');
  String get speechSaveEngine =>
      _text('speechService.saveEngine', 'Save engine');
  String get speechOptions => _text('speechService.options', 'Engine options');
  String speechRemoveEngine(String value) => _text(
    'speechService.removeEngine',
    'Remove {0}?',
    ['\u2068$value\u2069'],
  );
  String get speechRemoveHint => _text(
    'speechService.removeHint',
    'This removes the saved engine profile from Audio Studio.',
  );
  String speechSelected(String value) =>
      _text('speechService.selected', 'Selected {0}.', ['\u2068$value\u2069']);
  String speechRemoved(String value) =>
      _text('speechService.removed', 'Removed {0}.', ['\u2068$value\u2069']);
  String speechSaved(String value) =>
      _text('speechService.saved', 'Saved {0}.', ['\u2068$value\u2069']);
  String get speechSampleTest =>
      _text('speechService.sampleTest', 'Synthesis test');
  String get speechSample => _text('speechService.sample', 'Sample passage');
  String get speechSampleText => _text(
    'speechService.sampleText',
    'The lantern flickered once as the evening train left the station.',
  );
  String get speechTest => _text('speechService.test', 'Test synthesis');
  String get speechSampleHint => _text(
    'speechService.sampleHint',
    'Enter a short sample to test the voice.',
  );
  String speechMetadata(
    int rate,
    int channels,
    int bits,
    double seconds,
    int bytes,
  ) => _text(
    'speechService.metadata',
    '{0} Hz · {1} ch · {2}-bit · {3}s · {4} KB',
    [
      formatNumber(rate),
      formatNumber(channels),
      formatNumber(bits),
      NumberFormat('0.00', locale.toString()).format(seconds),
      NumberFormat('0.0', locale.toString()).format(bytes / 1024),
    ],
  );
  String speechConfirmPlay(String value) => _text(
    'speechService.confirmPlay',
    'Play with {0}?',
    ['\u2068$value\u2069'],
  );
  String speechConfirmProbe(String value) =>
      _text('speechService.confirmProbe', 'Test {0}?', ['\u2068$value\u2069']);
  String get speechShareSample => _text(
    'speechService.shareSample',
    'This server will receive the sample text. It may keep a copy.',
  );
  String get speechShareBook => _text(
    'speechService.shareBook',
    'This server will receive short passages from this book, including chapters you skip to or play automatically. It may keep a copy. Stop playback to end sharing.',
  );
  String get speechUseRemote =>
      _text('speechService.useRemote', 'Use Remote TTS');
  String get speechStopToChange =>
      _text('speechService.stopToChange', 'Stop playback to change engines.');
  String get speechUseTrusted => _text(
    'speechService.useTrusted',
    'Choose a trusted HTTPS server or a local HTTP server on the device running Omnira. Sign-in, access keys and redirects are unsupported.',
  );
  String get speechAddressHint => _text(
    'speechService.addressHint',
    'Base URL only. Audio must be 16-bit PCM WAV.',
  );
  String get speechSpeaker => _text('speechService.speaker', 'Speaker ID');
  String get speechSpeakerHint => _text(
    'speechService.speakerHint',
    'Optional for models with multiple speakers',
  );
  String get speechLanguageHint =>
      _text('speechService.languageHint', 'Optional language code');
  String speechPiperVoice(String value) => _text(
    'speechService.piperVoice',
    'Optional Piper voice, such as {0}',
    ['\u2068$value\u2069'],
  );
  String speechModelHint(String value) => _text(
    'speechService.modelHint',
    'Model ID on your server, such as {0}',
    ['\u2068$value\u2069'],
  );
  String speechVoiceHint(String value) => _text(
    'speechService.voiceHint',
    'Voice ID on your server, such as {0}',
    ['\u2068$value\u2069'],
  );
  String get speechSpeedLabel =>
      _text('speechService.speedLabel', 'Speed (0.25–4.0)');
  String get speechInputs => _text('speechService.inputs', 'Inputs');
  String get speechInputHint => _text(
    'speechService.inputHint',
    'JSON array in API order. Use {0} once.',
    ['"{text}"'],
  );
  String get speechOutputHint =>
      _text('speechService.outputHint', 'Use 0 for the first output.');
  String get speechLegacy =>
      _text('speechService.legacy', 'Legacy Gradio endpoint');
  String get speechSessionHint => _text(
    'speechService.sessionHint',
    'This choice lasts while the player is open. You’ll confirm before sending text.',
  );
  String get speechEndpoint => _text(
    'speechService.endpoint',
    'Use a trusted HTTPS address or local HTTP address without credentials or extra paths.',
  );
  String get speechIdentifier => _text(
    'speechService.identifier',
    'Check the voice, speaker ID and language code.',
  );
  String get speechModel => _text('speechService.model', 'Check the model ID.');
  String get speechSpeed =>
      _text('speechService.speed', 'Choose a speed from 0.25 to 4.0.');
  String get speechMethod => _text(
    'speechService.method',
    'Check the API name and enter an audio output index from 0 to 31.',
  );
  String get speechParameters => _text(
    'speechService.parameters',
    'Use a JSON array with {0} exactly once and only simple values.',
    ['"{text}"'],
  );
  String get speechRejected => _text(
    'speechService.rejected',
    'The voice server rejected the request. Check the engine settings.',
  );
  String get speechBusy => _text(
    'speechService.busy',
    'The voice server is busy. Try again shortly.',
  );
  String get speechTimeout => _text(
    'speechService.timeout',
    'The voice server took too long to respond. Try again.',
  );
  String get speechUnavailable => _text(
    'speechService.unavailable',
    'Could not reach the speech engine. Check the audio output and server settings.',
  );
  String get speechTooLarge => _text(
    'speechService.tooLarge',
    'The passage or audio response is too large. Try a shorter passage.',
  );
  String get speechBadResponse => _text(
    'speechService.badResponse',
    'The server did not return playable 16-bit PCM WAV audio.',
  );
  String get speechStorage => _text(
    'speechService.storage',
    'Could not access saved speech engines. Check local storage and try again.',
  );
  String get speechStale => _text(
    'speechService.stale',
    'The engine list changed in another session. Review the latest settings before trying again.',
  );
  String get speechName =>
      _text('speechService.name', 'Enter a display name for this engine.');
  String get speechProfileLimit => _text(
    'speechService.profileLimit',
    'You can save up to 128 voice engines. Remove an unused profile to add another.',
  );
  String get speechOlderPosition =>
      _text('speechService.olderPosition', 'Recover older position');
  String get speechOlderHint => _text(
    'speechService.olderHint',
    'Check for a position saved by an earlier version for this chapter. '
        'Audio stays stopped.',
  );
  String get speechOlderMissing => _text(
    'speechService.olderMissing',
    'No matching older position was found for this chapter. Your saved '
        'positions are unchanged.',
  );
  String get speechOlderConfirm =>
      _text('speechService.olderConfirm', 'Use the position in this chapter?');
  String get speechOlderDuplicate => _text(
    'speechService.olderDuplicate',
    'Several chapters have this title. The older position matches this text, '
        'but has no chapter number. You can try it here and keep the original '
        'position.',
  );
  String get speechOlderUse => _text('speechService.olderUse', 'Use position');
  String get speechMissingChapter => _text(
    'speechService.missingChapter',
    'This chapter is no longer available for playback.',
  );
  String get speechMoved =>
      _text('speechService.moved', 'Playback moved to another chapter.');
  String get speechPreference => _text(
    'speechService.preference',
    'Could not save this listening preference.',
  );
  String get speechEmptyChapter =>
      _text('speechService.emptyChapter', 'This chapter has no readable text.');
  String get speechUnsupported => _text(
    'speechService.unsupported',
    'Speech is unavailable on this device.',
  );
  String get speechLoadFailed =>
      _text('speechService.loadFailed', 'Could not load this chapter.');
  String get speechNextFailed => _text(
    'speechService.nextFailed',
    'The next chapter could not be loaded.',
  );
  String get speechLast =>
      _text('speechService.last', 'This is the last chapter.');
  String speechReplacePlaying(String value) => _text(
    'speechService.replacePlaying',
    'Listening to {0}. Starting here will replace it.',
    ['\u2068$value\u2069'],
  );
  String get speechClearPosition =>
      _text('speechService.clearPosition', 'Clear listening position');
  String get speechClearHint => _text(
    'speechService.clearHint',
    'Forget every book’s saved position on this device',
  );
  String get speechConfirmClear =>
      _text('speechService.confirmClear', 'Clear all listening positions?');
  String get speechClearDetail => _text(
    'speechService.clearDetail',
    'This removes saved listening positions for every book on this device. Your voice settings and reading progress will stay the same.',
  );
  String get speechAutomatic =>
      _text('speechService.automatic', 'Play next chapter automatically');
  String get speechTranslated =>
      _text('speechService.translated', 'Reading translated');
  String get speechOriginal =>
      _text('speechService.original', 'Reading original');
  String get speechSentences =>
      _text('speechService.sentences', 'Highlights sentences');
  String get speechParagraphs =>
      _text('speechService.paragraphs', 'Highlights paragraphs');
  String get speechPages =>
      _text('speechService.pages', 'Page through paragraphs');
  String get speechScroll => _text('speechService.scroll', 'Scroll paragraphs');
  String get speechEnableTimer =>
      _text('speechService.enableTimer', 'Enable Timer');
  String get speechTimerHint =>
      _text('speechService.timerHint', 'Auto-stop after set time');
  String speechTimerMinutes(int minutes) => _text(
    'speechService.timerMinutes',
    'Stops after {0} min',
    [formatNumber(minutes)],
  );
  String speechTimes(double value) => _text(
    'speechService.times',
    '{0} times',
    [NumberFormat('0.0', locale.toString()).format(value)],
  );
  String get speechProfileName =>
      _text('speechService.profileName', 'Profile name');
  String get speechLegacyPath => _text(
    'speechService.legacyPath',
    'Use the older {0} route.',
    ['\u2066/call/…\u2069'],
  );
}
