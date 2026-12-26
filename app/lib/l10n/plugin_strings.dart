part of 'app_strings.dart';

extension PluginStrings on AppStrings {
  String get pluginTitle => _text('plugin.title', 'Plugins');
  String get pluginSubtitle => _text(
    'plugin.subtitle',
    'Optional themes, voices, translators, reading timers and tools',
  );
  String get pluginPresets => _text('plugin.presets', 'Installed plugins');
  String get pluginThemes => _text('plugin.themes', 'Installed themes');
  String get pluginFile => _text('plugin.file', 'Install from file');
  String get pluginBrowse => _text('plugin.browse', 'Browse repository');
  String get pluginEmpty => _text('plugin.empty', 'No plugins installed');
  String get pluginEmptyHint => _text(
    'plugin.emptyHint',
    'Choose a repository or an Omnira plugin file. You can keep reading without any plugins.',
  );
  String get pluginNoCatalog =>
      _text('plugin.noCatalog', 'This repository has no compatible plugins.');
  String get pluginRepoHint => _text(
    'plugin.repoHint',
    'Choose a saved repository or enter its HTTPS index URL. Only the catalog is fetched when you browse.',
  );
  String pluginRollback(String v0) =>
      _text('plugin.rollback', 'Restore version {0}', [v0]);
  String pluginRollbackHint(String v0) => _text(
    'plugin.rollbackHint',
    'Restore the previous copy of {0} on this device? Your saved settings will stay in place.',
    [v0],
  );
  String pluginRemove(String v0) => _text('plugin.remove', 'Remove {0}?', [v0]);
  String get pluginRemoveHint => _text(
    'plugin.removeHint',
    'The plugin and its rollback copy will be removed. Saved voice profiles, translation settings and books will stay.',
  );
  String get pluginTrust => _text(
    'plugin.trust',
    'Install only from a source you trust. This package cannot read your books or start network requests on its own.',
  );
  String get pluginThemeHint => _text(
    'plugin.themeHint',
    'Select this theme in Appearance or the reader’s color settings.',
  );
  String get pluginSpeechHint => _text(
    'plugin.speechHint',
    'Open Audio Studio to review and save a new voice profile.',
  );
  String get pluginTranslationHint => _text(
    'plugin.translationHint',
    'Open translation settings to review the provider before use.',
  );
  String pluginSize(String v0) => _text('plugin.size', '{0} bytes', [v0]);
  String get pluginDigest => _text('plugin.digest', 'SHA-256 checksum');
  String get pluginLocal => _text('plugin.local', 'Local file');
  String get pluginCurrent =>
      _text('plugin.current', 'The installed version is up to date.');
  String get pluginMissing => _text(
    'plugin.missing',
    'This plugin is no longer listed. Your installed copy is still available.',
  );
  String pluginReady(String v0) =>
      _text('plugin.ready', '{0} is installed.', [v0]);
  String get pluginStale =>
      _text('plugin.stale', 'The plugin changed. Reload and review it again.');
  String get pluginNetwork => _text(
    'plugin.network',
    'Could not reach the plugin repository. Check the URL and your connection.',
  );
  String get pluginInvalid => _text(
    'plugin.invalid',
    'Check the repository URL or choose a valid Omnira plugin JSON file.',
  );
  String get pluginStorage => _text(
    'plugin.storage',
    'Could not access plugins on this device. Try again.',
  );
  String get pluginUnsupported => _text(
    'plugin.unsupported',
    'This plugin needs a different host version or capability.',
  );
  String get pluginConflict => _text(
    'plugin.conflict',
    'An update needs a newer version of the same plugin from its original source.',
  );
  String get pluginMismatch => _text(
    'plugin.mismatch',
    'The file differs from the package you reviewed. Installation stopped.',
  );
  String get pluginLimit => _text(
    'plugin.limit',
    'Each plugin can be up to 32 KiB. A library or catalog can hold up to 128 plugins.',
  );
  String pluginTimerInterval(int v0, int v1) => _text(
    'plugin.timerInterval',
    'Read for {0} min, rest for {1} min',
    [v0.toString(), v1.toString()],
  );
  String pluginTimerRest(String v0) =>
      _text('plugin.timerRest', 'Rest time remaining {0}', [v0]);
  String pluginTimerCycle(int v0, int v1) => _text(
    'plugin.timerCycle',
    'Session {0} of {1}',
    [v0.toString(), v1.toString()],
  );
  String get pluginTimerHint => _text(
    'plugin.timerHint',
    'Select this schedule in Reader settings under Reading breaks.',
  );
  String get pluginTimerDefault =>
      _text('plugin.timerDefault', 'Regular reminders');
  String get pluginBatch => _text(
    'plugin.batch',
    'Update the listed plugins together? Each will keep its previous version for rollback.',
  );
  String get pluginUpdated =>
      _text('plugin.updated', 'All reviewed plugins have been updated.');
  String pluginTimerLast(int v0, int v1) => _text(
    'plugin.timerLast',
    'Every {0} sessions, rest for {1} min',
    [v0.toString(), v1.toString()],
  );
  String get pluginBrowsePlugins =>
      _text('plugin.browsePlugins', 'Browse plugins');
  String get pluginReview =>
      _text('plugin.review', 'Review installation');
  String get pluginReviewHint =>
      _text('plugin.reviewHint', 'Review each package and website. Installing a tool doesn’t give it permission to send data.');
  String get pluginDependencies =>
      _text('plugin.dependencies', 'Dependencies');
  String get pluginReuse =>
      _text('plugin.reuse', 'Reuse installed version');
  String get pluginEnableFirst =>
      _text('plugin.enableFirst', 'Enable the required plugin before continuing.');
  String get pluginGroupRollback =>
      _text('plugin.groupRollback', 'Undo group installation');
  String get pluginGroupHint =>
      _text('plugin.groupHint', 'Rolling back can restore the whole group and remove packages added with it. Your library stays intact.');
  String get pluginTool =>
      _text('plugin.tool', 'Tool');
  String get pluginRun =>
      _text('plugin.run', 'Run tool');
  String get pluginToolHint =>
      _text('plugin.toolHint', 'Review input and permissions before each run.');
  String get pluginLocalRun =>
      _text('plugin.localRun', 'This runs on your device.');
  String get pluginRunConsent =>
      _text('plugin.runConsent', 'Send the selected input to the website shown above for this run?');
  String get pluginInput =>
      _text('plugin.input', 'Input text');
  String get pluginPrompt =>
      _text('plugin.prompt', 'Instructions (optional)');
  String get pluginPickFile =>
      _text('plugin.pickFile', 'Choose file');
  String get pluginPickImage =>
      _text('plugin.pickImage', 'Choose image');
  String get pluginSelected =>
      _text('plugin.selected', 'Selected input');
  String get pluginOutput =>
      _text('plugin.output', 'Result');
  String get pluginSave =>
      _text('plugin.save', 'Save result');
  String get pluginSaved =>
      _text('plugin.saved', 'Result saved.');
  String get pluginToolFailed =>
      _text('plugin.toolFailed', 'The tool couldn’t finish this request.');
  String get pluginPrivacy =>
      _text('plugin.privacy', 'Unlock the app and turn off incognito mode to use this tool.');
  String get pluginTooLarge =>
      _text('plugin.tooLarge', 'The input exceeds the limit for this tool.');
  String get pluginOpenSource =>
      _text('plugin.openSource', 'Open source');
  String get pluginDictionary =>
      _text('plugin.dictionary', 'Dictionary');
  String get pluginMetadata =>
      _text('plugin.metadata', 'Metadata');
  String get pluginTextProcessing =>
      _text('plugin.textProcessing', 'Text processing');
  String get pluginRecommendations =>
      _text('plugin.recommendations', 'Recommendations');
  String get pluginOcr =>
      _text('plugin.ocr', 'Text recognition');
  String get pluginImageTranslation =>
      _text('plugin.imageTranslation', 'Image translation');
  String get pluginAi =>
      _text('plugin.ai', 'AI');
  String get pluginPreviewFetch =>
      _text('plugin.previewFetch', 'Download these packages and their dependency details for review? You can decide what to install afterward.');
  String get pluginIndividual =>
      _text('plugin.individual', 'Review this update separately to approve its dependencies.');
  String get pluginConsentDenied =>
      _text('plugin.consentDenied', 'Permission for this operation wasn’t granted.');
  String get pluginInputLimit =>
      _text('plugin.inputLimit', 'Maximum input size');
  String get pluginWebsite =>
      _text('plugin.website', 'Website access');
  String get pluginNoMatch =>
      _text('plugin.noMatch', 'No entry matches this word. Try another spelling.');
  String get pluginPageScope =>
      _text('plugin.pluginPageScope', 'Only this page and any instructions you add will be sent if you approve. The result won’t change your book.');
}
