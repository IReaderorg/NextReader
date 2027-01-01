part of 'app_strings.dart';

extension TranslationServiceStrings on AppStrings {
  String get translationCheckProgress => _text(
    'translationService.checkProgress',
    'Could not check the translation. Retry to check the same request without sending the chapter again.',
  );
  String get translationQueueTitle =>
      _text('translationService.queueTitle', 'Queue translation');
  String get translationQueue => _text('translationService.queue', 'Queue');
  String translationQueueChapters(int count) => _plural(
    'translationService.queueChapters',
    count,
    const {'one': 'Queue {0} chapter', 'other': 'Queue {0} chapters'},
  );
  String translationApproval(String origin) => _text(
    'translationService.approval',
    'Translating sends this chapter to {0} with your reading rules applied. The server may keep the text. Continue only if you trust it.',
    ['\u2066$origin\u2069'],
  );
  String translationBatchApproval(String origin) => _text(
    'translationService.batchApproval',
    'The background queue sends the selected chapters to {0} with your reading rules applied. The server may keep the text. Continue only if you trust it.',
    ['\u2066$origin\u2069'],
  );
  String get translationApiKey =>
      _text('translationService.apiKey', 'API key (optional)');
  String get translationKeyHint => _text(
    'translationService.keyHint',
    'Used only for this chapter and never saved.',
  );
  String get translationSavedKeyHint => _text(
    'translationService.savedKeyHint',
    "Stored in this device's secure vault when you save. Used automatically for this provider.",
  );
  String get translationBatchKeyHint => _text(
    'translationService.batchKeyHint',
    'Used only for this selection and never saved.',
  );
  String get translationUseGlossary =>
      _text('translationService.useGlossary', 'Use glossary');
  String get translationStale => _text(
    'translationService.stale',
    'The chapter or translation settings changed. Review them before trying again.',
  );
  String get translationInterrupted => _text(
    'translationService.interrupted',
    'This task started in another session. Check whether it is still running before you retry.',
  );
  String get translationRemoveTask =>
      _text('translationService.removeTask', 'Remove interrupted task?');
  String get translationRemoveTaskHint => _text(
    'translationService.removeTaskHint',
    'This discards any unfinished translation and prevents the other session from saving it. Saved translations stay on this device.',
  );
  String get translationClearTasks => _text(
    'translationService.clearTasks',
    'Clear inactive tasks for all books?',
  );
  String get translationClearTasksHint => _text(
    'translationService.clearTasksHint',
    'Failed and cancelled tasks lose their partial translations. Saved translations and tasks from other sessions are kept.',
  );
  String get translationQueueUnavailable => _text(
    'translationService.queueUnavailable',
    'Could not update the translation queue',
  );
  String get translationDownloadFirst => _text(
    'translationService.downloadFirst',
    'Download chapters before translating them.',
  );
  String get translationViewQueue =>
      _text('translationService.viewQueue', 'View queue');
  String get translationSettingsTitle =>
      _text('translationService.settingsTitle', 'Translation Settings');
  String get translationBilingualHint => _text(
    'translationService.bilingualHint',
    'Show original and translated text together',
  );
  String get translationAutoNext => _text(
    'translationService.autoNext',
    'Show saved translations when advancing',
  );
  String get translationAutoNextHint => _text(
    'translationService.autoNextHint',
    'Open the next chapter with its saved translation. No text is sent to a server.',
  );
  String get translationManage => _text(
    'translationService.manage',
    'Manage translation providers & glossary',
  );
  String get translationApplyReplacements =>
      _text('translationService.applyReplacements', 'Apply replacements');
  String get translationPairFailed => _text(
    'translationService.pairFailed',
    'Could not pair paragraphs. Showing the translation only.',
  );
  String get translationQueueLimit => _text(
    'translationService.queueLimit',
    'Try fewer or shorter chapters, or clear finished tasks from the queue.',
  );
}
