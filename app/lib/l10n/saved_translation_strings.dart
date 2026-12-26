part of 'app_strings.dart';

extension SavedTranslationStrings on AppStrings {
  String get savedTranslationTitle =>
      _text('savedTranslation.title', 'Saved translations');
  String get savedTranslationChapters =>
      _text('savedTranslation.chapters', 'Saved chapters');
  String get savedTranslationQueue =>
      _text('savedTranslation.queue', 'Background queue');
  String get savedTranslationRemoved =>
      _text('savedTranslation.removed', 'Removed saved translation');
  String get savedTranslationRemoveFailed => _text(
    'savedTranslation.removeFailed',
    'Could not remove saved translation.',
  );
  String get savedTranslationLoadFailed => _text(
    'savedTranslation.loadFailed',
    'Could not load the saved translation.',
  );
  String get savedTranslationSaveFailed =>
      _text('savedTranslation.saveFailed', 'Could not save this translation.');
  String get savedTranslationListFailed =>
      _text('savedTranslation.listFailed', 'Could not load saved translations');
  String get savedTranslationStorageHint => _text(
    'savedTranslation.storageHint',
    'Check your storage connection and retry.',
  );
  String get savedTranslationEmpty =>
      _text('savedTranslation.empty', 'No saved translations');
  String get savedTranslationEmptyHint => _text(
    'savedTranslation.emptyHint',
    'Translated chapters are saved automatically so you do not have to translate them twice.',
  );
  String get savedTranslationDelete =>
      _text('savedTranslation.delete', 'Delete saved translation');
  String get savedTranslationClear =>
      _text('savedTranslation.clear', 'Clear saved translation');
  String get savedTranslationPaused =>
      _text('savedTranslation.paused', 'Paused');
  String get savedTranslationQueued =>
      _text('savedTranslation.queued', 'Queued');
  String get savedTranslationPreparing =>
      _text('savedTranslation.preparing', 'Preparing…');
  String get savedTranslationSaved => _text('savedTranslation.saved', 'Saved');
  String get savedTranslationCancelled =>
      _text('savedTranslation.cancelled', 'Translation cancelled.');
  String get savedTranslationFailed =>
      _text('savedTranslation.failed', 'Translation failed. Try again.');
  String get savedTranslationTimeout => _text(
    'savedTranslation.timeout',
    'The server took too long. Retry when ready.',
  );
  String get savedTranslationRejected => _text(
    'savedTranslation.rejected',
    'Check the language codes and server settings.',
  );
  String get savedTranslationCredentials => _text(
    'savedTranslation.credentials',
    'Check the API key for this server.',
  );
  String get savedTranslationBusy => _text(
    'savedTranslation.busy',
    'The server is busy. Wait a moment, then retry.',
  );
  String get savedTranslationUnavailable => _text(
    'savedTranslation.unavailable',
    'Could not reach your server. Check its address and connection.',
  );
  String get savedTranslationTooLarge => _text(
    'savedTranslation.tooLarge',
    'The chapter or translation exceeds the size limit.',
  );
  String get savedTranslationBadResponse => _text(
    'savedTranslation.badResponse',
    'The server returned an incomplete translation.',
  );
  String get savedTranslationNoText => _text(
    'savedTranslation.noText',
    'This chapter has no text left to translate.',
  );

  String savedTranslationChapter(int number) => _text(
    'savedTranslation.chapter',
    '{0} {1}',
    [chapter, formatNumber(number)],
  );

  String savedTranslationProgress(int done, int total) => _text(
    'savedTranslation.progress',
    'Translating {0}/{1}…',
    [formatNumber(done), formatNumber(total)],
  );

  String savedTranslationSummary(String source, String target, int count) {
    final characters = _plural('savedTranslation.characters', count, const {
      'one': '{0} char',
      'other': '{0} chars',
    });
    return _text('savedTranslation.summary', '{0} to {1} · {2}', [
      source == 'auto' ? auto : source,
      target,
      characters,
    ]);
  }

  String get savedTranslationSearch => _text(
    'savedTranslation.search',
    'Search by title, chapter number or language',
  );
  String get savedTranslationChanged => _text(
    'savedTranslation.changed',
    'The saved translation changed. Review it again before deleting.',
  );
  String get savedTranslationUpgrade => _text(
    'savedTranslation.upgrade',
    'Update the server to search saved translations and safely delete them.',
  );
  String get savedTranslationQueryLength =>
      _text('savedTranslation.queryLength', 'Use up to 256 characters.');
  String get savedTranslationLegacyList =>
      _text('savedTranslation.legacyList', 'Show the full list');
}
