part of 'app_strings.dart';

extension FilingStrings on AppStrings {
  String get filingDefaultChoice =>
      _text('filing.defaultChoice', 'Default category');
  String get filingAsk => _text('filing.ask', 'Always ask');
  String get filingNone => _text('filing.none', 'No category');
  String filingChoose(String v0) =>
      _text('filing.choose', 'Choose a category for {0}', [v0]);
  String get filingChanged => _text(
    'filing.changed',
    'Categories changed. Open the list again to choose a category.',
  );
  String get filingSaved => _text(
    'filing.saved',
    'Book saved. Choose its category from the library.',
  );
  String get filingReset => _text('filing.reset', 'Reset categories');
  String get filingResetHint => _text(
    'filing.resetHint',
    'Review assignments and rules, or undo the last reset.',
  );
  String filingResetDetail(String v0, String v1, String v2) => _text(
    'filing.resetDetail',
    'Categories: {0} · Book assignments: {1} · Rules: {2}\n\nRemove these and clear the default category. Your books and reading progress stay on this device. You can undo here until you add categories, change the filing preference or replace a linked book. Sync may bring categories back.',
    [v0, v1, v2],
  );
  String get filingEmpty => _text(
    'filing.empty',
    'There are no categories or filing preferences to reset.',
  );
  String get filingRestored => _text('filing.restored', 'Categories restored.');
  String get filingResetDone => _text(
    'filing.resetDone',
    'Categories reset. Open Reset categories again to undo.',
  );
  String get filingUndo => _text('filing.undo', 'Undo category reset');
  String filingUndoDetail(String v0, String v1, String v2) => _text(
    'filing.undoDetail',
    'Restore the default and the previous filing for these books?\n\nCategories: {0} · Book assignments: {1} · Rules: {2}',
    [v0, v1, v2],
  );
  String get filingConflict => _text(
    'filing.conflict',
    'The library changed. Review the categories again. A replaced or removed book can prevent recovery.',
  );
  String filingBatchChoose(String v0) => _text(
    'filing.filingBatchChoose',
    'Choose a category for the imported books ({0})',
    [v0],
  );
  String get filingBatchSaved => _text(
    'filing.filingBatchSaved',
    'Some imported books could not be filed. Choose their categories from the library.',
  );
}
