part of 'app_strings.dart';

extension ChapterLanguageStrings on AppStrings {
  String get chapterLanguageShow =>
      _text('chapterLanguage.show', 'Show translated content');
  String get chapterLanguageShowHint => _text(
    'chapterLanguage.showHint',
    'Use the saved translation when opening a chapter. You can still switch to the original.',
  );
  String get chapterLanguageNextHint => _text(
    'chapterLanguage.nextHint',
    'Offer to translate one downloaded chapter after the current translation is saved. Review the chapter before starting.',
  );
  String get chapterLanguageNow =>
      _text('chapterLanguage.now', 'Translate now');
  String chapterLanguageAdd(String v0) =>
      _text('chapterLanguage.add', 'Also translate “{0}”', [v0]);
  String get chapterLanguageDisclosure => _text(
    'chapterLanguage.disclosure',
    'Queue this chapter with the same provider, language settings and key after saving. Only this translation is queued. Existing translations are preserved.',
  );
  String get chapterLanguageQueued =>
      _text('chapterLanguage.queued', 'Next chapter queued for translation.');
  String get chapterLanguageSkipped => _text(
    'chapterLanguage.skipped',
    'This translation was saved. Check the translation queue before retrying the next chapter.',
  );
  String get chapterLanguageSave =>
      _text('chapterLanguage.save', 'Save chapter translations automatically');
  String get chapterLanguageSaveHint => _text(
    'chapterLanguage.saveHint',
    'Keep translations for offline reading. You can change this for each chapter before translating.',
  );
  String get chapterLanguageSaveThis =>
      _text('chapterLanguage.saveThis', 'Save this translation');
  String get chapterLanguageTemporary => _text(
    'chapterLanguage.temporary',
    'Preview only. Leaving this chapter discards the preview and keeps any saved copy.',
  );
  String get chapterLanguageClosePreview =>
      _text('chapterLanguage.closePreview', 'Close translation preview');
  String get chapterLanguageGlossary =>
      _text('chapterLanguage.glossary', 'Apply glossary to translations');
  String get chapterSearchHint =>
      _text('chapterLanguage.searchHint', 'Title or #12 for chapter 12');
}
