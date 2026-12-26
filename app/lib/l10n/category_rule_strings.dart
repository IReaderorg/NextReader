part of 'app_strings.dart';

extension CategoryRuleStrings on AppStrings {
  String get categoryRuleOrganize =>
      _text('categoryRule.organize', 'Organize book');
  String get categoryRuleNewCategory =>
      _text('categoryRule.newCategory', 'New category');
  String get categoryRuleCreate =>
      _text('categoryRule.create', 'Create category');
  String get categoryRuleDelete =>
      _text('categoryRule.delete', 'Delete category');
  String categoryRuleConfirmDelete(String name) =>
      _text('categoryRule.confirmDelete', 'Delete “{0}”?', [name]);
  String get categoryRuleKeepBooks =>
      _text('categoryRule.keepBooks', 'The books will stay in your library.');
  String get categoryRuleLoadFailed =>
      _text('categoryRule.loadFailed', 'Could not load categories.');
  String get categoryRuleChangeFailed => _text(
    'categoryRule.changeFailed',
    'Could not change this category. Check the name and try again.',
  );
  String get categoryRuleSelectionFailed => _text(
    'categoryRule.selectionFailed',
    'Could not save the current category.',
  );
  String get categoryRuleAllBooks =>
      _text('categoryRule.allBooks', 'All books');
  String get categoryRuleSmart =>
      _text('categoryRule.smart', 'Smart categories');
  String categoryRuleSmartCount(String label, int count) => _text(
    'categoryRule.smartCount',
    '{0} ({1})',
    [label, formatNumber(count)],
  );
  String get categoryRuleFavorites =>
      _text('categoryRule.favorites', 'Favorites');
  String get categoryRuleFinished => _text('categoryRule.finished', 'Finished');
  String get categoryRuleUncategorized =>
      _text('categoryRule.uncategorized', 'Uncategorized');
  String get categoryRuleAuto => _text('categoryRule.auto', 'Auto-rule');
  String categoryRuleForCategory(String name) =>
      _text('categoryRule.forCategory', 'Auto-rule for {0}', [name]);
  String get categoryRuleTitleContains =>
      _text('categoryRule.titleContains', 'Title contains');
  String get categoryRuleAuthorContains =>
      _text('categoryRule.authorContains', 'Author contains');
  String get categoryRuleMinChapters =>
      _text('categoryRule.minChapters', 'Min chapters');
  String get categoryRuleTitleKeyword =>
      _text('categoryRule.titleKeyword', 'Title keyword');
  String get categoryRuleAuthorKeyword =>
      _text('categoryRule.authorKeyword', 'Author keyword');
  String get categoryRuleMinimum =>
      _text('categoryRule.minimum', 'Minimum chapters');
  String categoryRuleTitleValue(String value) =>
      _text('categoryRule.titleValue', 'Title contains “{0}”', [value]);
  String categoryRuleAuthorValue(String value) =>
      _text('categoryRule.authorValue', 'Author contains “{0}”', [value]);
  String get categoryRuleFavoritesOnly =>
      _text('categoryRule.favoritesOnly', 'Favorite books');
  String get categoryRuleDownloadedOnly =>
      _text('categoryRule.downloadedOnly', 'Has offline chapters');
  String get categoryRuleFinishedOnly =>
      _text('categoryRule.finishedOnly', 'Finished books');
  String categoryRuleMinimumValue(String value) =>
      _text('categoryRule.minimumValue', 'Minimum chapters · {0}', [value]);
  String categoryRuleDisabled(String value) =>
      _text('categoryRule.disabled', '{0} (disabled)', [value]);
  String get categoryRuleEnabled =>
      _text('categoryRule.enabled', 'Enable this rule');
  String get categoryRuleKeyword =>
      _text('categoryRule.keyword', 'Enter a keyword to match.');
  String get categoryRuleThreshold =>
      _text('categoryRule.threshold', 'Enter a positive chapter count.');
  String get categoryRuleValue => _text(
    'categoryRule.value',
    'Use a shorter keyword without control characters.',
  );
  String get categoryRuleConflict => _text(
    'categoryRule.conflict',
    'This rule changed. Reopen it to see the latest version.',
  );
  String get categoryRuleSaveFailed =>
      _text('categoryRule.saveFailed', 'Could not save the rule. Try again.');
  String get categoryRuleRemoveFailed => _text(
    'categoryRule.removeFailed',
    'Could not remove the rule. Try again.',
  );
  String get categoryRuleApplyFailed => _text(
    'categoryRule.applyFailed',
    'Could not apply the rules. Try again.',
  );
  String get categoryRuleRemove => _text('categoryRule.remove', 'Remove rule');
  String get categoryRuleSave => _text('categoryRule.save', 'Save rule');
  String categoryRuleSaved(String name) =>
      _text('categoryRule.saved', 'Auto-rule saved for {0}.', [name]);
  String get categoryRuleRemoved =>
      _text('categoryRule.removed', 'Auto-rule removed.');
  String get categoryRuleNoChanges =>
      _text('categoryRule.noChanges', 'No new matches.');
  String categoryRuleApplied(int assigned, int rules) => _text(
    'categoryRule.applied',
    'New category assignments · {0}. Rules checked · {1}.',
    [formatNumber(assigned), formatNumber(rules)],
  );
  String categoryRuleApply(int count) => _plural(
    'categoryRule.apply',
    count,
    const {'one': 'Apply {0} auto-rule', 'other': 'Apply {0} auto-rules'},
  );
  String get categoryRuleFull => _text(
    'categoryRule.full',
    'Rule limit reached. Remove a rule before adding another.',
  );
  String get categoryRuleMembershipLimit => _text(
    'categoryRule.membershipLimit',
    'Too many category assignments. No changes were made.',
  );
  String categoryRuleNewAssignments(int count) => _text(
    'categoryRule.newAssignments',
    'New category assignments · {0}',
    [formatNumber(count)],
  );
  String get categoryRulePlanChanged => _text(
    'categoryRule.planChanged',
    'The rules or matching books changed. Review them again before applying.',
  );
}
