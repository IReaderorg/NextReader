part of 'app_strings.dart';

extension ReadingRuleStrings on AppStrings {
  String get readingRuleTitle =>
      _text('readingRule.title', 'Text & translation');
  String get readingRuleResetTitle =>
      _text('readingRule.resetTitle', 'Reset translation settings?');
  String get readingRuleResetHint => _text(
    'readingRule.resetHint',
    'This deletes local replacements, filters, glossary terms and translation server settings.',
  );
  String get readingRuleResetFailed =>
      _text('readingRule.resetFailed', 'Could not reset translation settings.');
  String get readingRuleLoadFailed =>
      _text('readingRule.loadFailed', 'Could not load settings');
  String get readingRuleLoadHint => _text(
    'readingRule.loadHint',
    'Your books are unchanged. Try again or reset the settings on this device.',
  );
  String get readingRuleResetSettings =>
      _text('readingRule.resetSettings', 'Reset settings');
  String get readingRuleReplacements =>
      _text('readingRule.replacements', 'Text replacements');
  String get readingRuleReplacementsHint => _text(
    'readingRule.replacementsHint',
    'Change or remove words while reading',
  );
  String get readingRuleFilters =>
      _text('readingRule.filters', 'Content filters');
  String get readingRuleFiltersHint => _text(
    'readingRule.filtersHint',
    'Hide watermarks, ads and translator notes',
  );
  String get readingRuleGlossaryHint => _text(
    'readingRule.glossaryHint',
    'Choose how to translate names, places and terms',
  );
  String get readingRuleGlobalHint => _text(
    'readingRule.globalHint',
    'These rules apply to all books. Open a book to add exceptions.',
  );
  String get readingRuleBookHint => _text(
    'readingRule.bookHint',
    'Rules for this book take priority when a term appears in both lists.',
  );
  String get readingRuleServer =>
      _text('readingRule.server', 'Translation server');
  String get readingRuleNotConfigured =>
      _text('readingRule.notConfigured', 'Not configured');
  String get readingRuleSync => _text('readingRule.sync', 'Sync glossaries');
  String get readingRuleSyncHint => _text(
    'readingRule.syncHint',
    'Upload all glossary terms, notes and book titles to your community account',
  );
  String get readingRuleSyncFailed => _text(
    'readingRule.syncFailed',
    'Could not finish syncing. Check your account and connection.',
  );
  String readingRuleSyncConfirm(String destination) => _text(
    'readingRule.syncConfirm',
    'Upload every glossary term to your account at {0}? This includes disabled terms, translations, notes and book titles. Entries stay private.',
    [destination],
  );
  String get readingRuleSyncConflict => _text(
    'readingRule.syncConflict',
    'Two glossary entries use the same source term in the same scope. Merge them or change one before uploading.',
  );
  String get readingRuleSyncStale => _text(
    'readingRule.syncStale',
    'Your glossary or project changed. Review the latest settings before uploading again.',
  );
  String get readingRuleSyncPartial => _text(
    'readingRule.syncPartial',
    'Only some terms were uploaded. Your local glossary is unchanged. Check the destination before trying again.',
  );
  String readingRuleSyncResult(int uploaded) =>
      _plural('readingRule.syncedTerms', uploaded, const {
        'zero': 'There are no glossary terms to upload.',
        'one': 'Uploaded {0} glossary term.',
        'other': 'Uploaded {0} glossary terms.',
      });
  String readingRuleBook(int id) =>
      _text('readingRule.book', 'Book {0}', [formatNumber(id)]);
  String get readingRuleSavedQueue =>
      _text('readingRule.savedQueue', 'Saved translations & queue');
  String get readingRuleSavedQueueHint => _text(
    'readingRule.savedQueueHint',
    'View saved chapters and background queue',
  );
  String get readingRuleTranslateHint => _text(
    'readingRule.translateHint',
    'Choose Translate in the reader to send a chapter to your server. Your original books stay unchanged.',
  );
  String readingRuleLanguagePair(String source, String target) => _text(
    'readingRule.languagePair',
    '{0} to {1}',
    [source == 'auto' ? auto : source, target],
  );
  String get readingRuleAddTerm => _text('readingRule.addTerm', 'Add term');
  String get readingRuleEditTerm => _text('readingRule.editTerm', 'Edit term');
  String get readingRuleAddReplacement =>
      _text('readingRule.addReplacement', 'Add replacement');
  String get readingRuleEditReplacement =>
      _text('readingRule.editReplacement', 'Edit replacement');
  String get readingRuleAddFilter =>
      _text('readingRule.addFilter', 'Add content filter');
  String get readingRuleEditFilter =>
      _text('readingRule.editFilter', 'Edit content filter');
  String get readingRuleRemoveLines =>
      _text('readingRule.removeLines', 'Remove matching lines');
  String get readingRuleRemoveMatches =>
      _text('readingRule.removeMatches', 'Remove matches');
  String get readingRuleRegex =>
      _text('readingRule.regex', 'Regular expression');
  String get readingRuleMatchCase =>
      _text('readingRule.matchCase', 'Match case');
  String readingRuleEnable(String text) =>
      _text('readingRule.enable', 'Enable {0}', [text]);
  String get readingRuleReorder => _text('readingRule.reorder', 'Reorder rule');
  String get readingRuleMoveUp => _text('readingRule.moveUp', 'Move up');
  String get readingRuleMoveDown => _text('readingRule.moveDown', 'Move down');
  String get readingRuleThisBook => _text('readingRule.thisBook', 'This book');
  String get readingRuleBookOnly =>
      _text('readingRule.bookOnly', 'This book only');
  String get readingRuleGlossaryInfo => _text(
    'readingRule.glossaryInfo',
    'Longer terms match first. Notes are included when you sync your glossary.',
  );
  String get readingRuleReplacementsInfo => _text(
    'readingRule.replacementsInfo',
    'Replacements run from top to bottom. Leave the replacement blank to remove matches.',
  );
  String get readingRuleFiltersInfo => _text(
    'readingRule.filtersInfo',
    'Filters remove matching lines before reading and translation.',
  );
  String get readingRuleEmptyGlossary =>
      _text('readingRule.emptyGlossary', 'No terms yet');
  String get readingRuleEmptyReplacements =>
      _text('readingRule.emptyReplacements', 'No replacements yet');
  String get readingRuleEmptyFilters =>
      _text('readingRule.emptyFilters', 'No content filters yet');
  String get readingRuleTerm => _text('readingRule.term', 'Original term');
  String get readingRuleFind => _text('readingRule.find', 'Find');
  String get readingRulePattern =>
      _text('readingRule.pattern', 'Pattern to remove');
  String get readingRuleLiteral =>
      _text('readingRule.literal', 'Literal text only');
  String get readingRuleFilterHint => _text(
    'readingRule.filterHint',
    'Remove any line that matches the text or pattern.',
  );
  String get readingRuleReplace => _text('readingRule.replace', 'Replace with');
  String get readingRuleReplaceHint =>
      _text('readingRule.replaceHint', 'Leave empty to remove matches');
  String get readingRuleCategory => _text('readingRule.category', 'Category');
  String get readingRuleRegexHint => _text(
    'readingRule.regexHint',
    'Match lines using a pattern instead of literal text.',
  );
  String get readingRuleNotes => _text('readingRule.notes', 'Notes (optional)');
  String get readingRuleCharacter =>
      _text('readingRule.character', 'Character');
  String get readingRulePlace => _text('readingRule.place', 'Place');
  String get readingRuleItem => _text('readingRule.item', 'Item');
  String get readingRuleCustom => _text('readingRule.custom', 'Custom');
  String get readingRulePresetLatest =>
      _text('readingRule.presetLatest', 'Read latest chapters at');
  String get readingRulePresetTranslator =>
      _text('readingRule.presetTranslator', 'Translator:');
  String get readingRulePresetEditor =>
      _text('readingRule.presetEditor', 'Editor:');
  String get readingRulePresetSupport =>
      _text('readingRule.presetSupport', 'Support us on Patreon');
  String get readingRuleRemoveTitle =>
      _text('readingRule.removeTitle', 'Remove this entry?');
  String get readingRuleRemoveHint =>
      _text('readingRule.removeHint', 'This will remove it from this device.');
  String get readingRuleEngine =>
      _text('readingRule.engine', 'Translation engine');
  String get readingRuleLibreTranslate =>
      _text('readingRule.libreTranslate', 'LibreTranslate');
  String get readingRuleOpenAi =>
      _text('readingRule.openAi', 'OpenAI-compatible');
  String get readingRuleDeepL => _text('readingRule.deepL', 'DeepL');
  String get readingRuleLibreHint => _text(
    'readingRule.libreHint',
    'Choose a trusted LibreTranslate server. Saving sends no chapter text.',
  );
  String get readingRuleOpenAiHint => _text(
    'readingRule.openAiHint',
    'Use a server that supports the OpenAI chat completions API.',
  );
  String get readingRuleDeepLHint => _text(
    'readingRule.deepLHint',
    'Use the DeepL Free or Pro API, or a trusted compatible proxy.',
  );
  String get readingRuleUrl => _text('readingRule.url', 'Server URL');
  String get readingRuleUrlHint => _text(
    'readingRule.urlHint',
    'Use HTTPS or the loopback address of this device.',
  );
  String get readingRuleModel => _text('readingRule.model', 'Model');
  String get readingRuleModelHint =>
      _text('readingRule.modelHint', 'Required for OpenAI-compatible servers.');
  String get readingRulePrompt =>
      _text('readingRule.prompt', 'Custom instructions (optional)');
  String get readingRulePromptHint => _text(
    'readingRule.promptHint',
    'Keep character names and the tone of the novel consistent.',
  );
  String get readingRuleFrom => _text('readingRule.from', 'From');
  String get readingRuleFromHint =>
      _text('readingRule.fromHint', 'Language code or auto');
  String get readingRuleTo => _text('readingRule.to', 'To');
  String get readingRuleToHint =>
      _text('readingRule.toHint', 'Language code, such as en or es');
  String get readingRuleApiKeyHint => _text(
    'readingRule.apiKeyHint',
    'Enter an API key only when translating. Omnira never saves it.',
  );
  String get readingRuleServerInvalid => _text(
    'readingRule.serverInvalid',
    'Check the server URL, language codes and model. The source and target languages must be different.',
  );
  String get readingRuleLibreUrl =>
      _text('readingRule.libreUrl', 'https://translate.example');
  String get readingRuleOpenAiUrl => _text(
    'readingRule.openAiUrl',
    'https://api.openai.com/v1/chat/completions',
  );
  String get readingRuleDeepLUrl =>
      _text('readingRule.deepLUrl', 'https://api-free.deepl.com/v2/translate');
  String get readingRuleModelExample =>
      _text('readingRule.modelExample', 'gpt-4o-mini');
  String get readingRuleInvalid => _text(
    'readingRule.invalid',
    'Check the text and its length. Glossary terms need a translation.',
  );
  String get readingRuleLimit => _text(
    'readingRule.limit',
    'Rule limit reached. Remove a rule before adding another.',
  );
  String get readingRuleDuplicate => _text(
    'readingRule.duplicate',
    'A rule for this text already exists in this list.',
  );
  String get readingRulePatternError => _text(
    'readingRule.patternError',
    'Check the regular expression. Lookarounds and backreferences are unsupported.',
  );
  String get readingRuleTooLong => _text(
    'readingRule.tooLong',
    'The text is too long. Try a shorter passage.',
  );
  String get readingRuleExpansion => _text(
    'readingRule.expansion',
    'The result is too long. Shorten the replacements or disable some rules.',
  );
  String get readingRuleComplexity => _text(
    'readingRule.complexity',
    'The filters are too complex. Simplify a pattern or disable some filters.',
  );
  String get readingRuleStale => _text(
    'readingRule.stale',
    'Rules changed elsewhere. Review the latest list and try again.',
  );
  String get readingRuleDraftConflict => _text(
    'readingRule.draftConflict',
    'Rules changed elsewhere. Copy any edits you want to keep before closing this draft.',
  );
  String get readingRuleReviewRules =>
      _text('readingRule.reviewRules', 'Review rules');
  String get readingRuleServerConflict => _text(
    'readingRule.serverConflict',
    'Settings changed elsewhere. Copy any edits you want to keep, then close this draft to reload.',
  );
  String get readingRuleBatchUpgrade => _text(
    'readingRule.batchUpgrade',
    'Update the reader server to change several rules at once.',
  );
  String get readingRuleStorage =>
      _text('readingRule.storage', 'Could not save changes. Try again.');
  String get readingRuleReloadFailed =>
      _text('readingRule.reloadFailed', 'Could not reload the rules.');
  String readingRuleQueued(int count) => _plural(
    'readingRule.queued',
    count,
    const {'one': '{0} chapter queued', 'other': '{0} chapters queued'},
  );
}
