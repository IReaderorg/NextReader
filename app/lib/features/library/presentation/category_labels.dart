import '../../../l10n/app_strings.dart';
import '../domain/category_rules.dart';
import '../domain/shelf/shelf_view.dart';

extension SmartCategoryLabel on SmartCategory {
  String label(AppStrings strings) => switch (this) {
    SmartCategory.inProgress => strings.inProgress,
    SmartCategory.unread => strings.unread,
    SmartCategory.downloaded => strings.downloaded,
    SmartCategory.finished => strings.categoryRuleFinished,
    SmartCategory.favorites => strings.categoryRuleFavorites,
    SmartCategory.uncategorized => strings.categoryRuleUncategorized,
  };
}

extension CategoryRuleLabel on CategoryRuleKind {
  String label(AppStrings strings) => switch (this) {
    CategoryRuleKind.titleContains => strings.categoryRuleTitleContains,
    CategoryRuleKind.authorContains => strings.categoryRuleAuthorContains,
    CategoryRuleKind.favoritesOnly => strings.categoryRuleFavorites,
    CategoryRuleKind.downloadedOnly => strings.downloaded,
    CategoryRuleKind.finishedOnly => strings.categoryRuleFinished,
    CategoryRuleKind.minChapters => strings.categoryRuleMinChapters,
  };
}

extension CategoryRuleSummary on CategoryAutoRule {
  String summary(AppStrings strings) {
    final description = switch (kind) {
      CategoryRuleKind.titleContains => strings.categoryRuleTitleValue(value),
      CategoryRuleKind.authorContains => strings.categoryRuleAuthorValue(value),
      CategoryRuleKind.favoritesOnly => strings.categoryRuleFavoritesOnly,
      CategoryRuleKind.downloadedOnly => strings.categoryRuleDownloadedOnly,
      CategoryRuleKind.finishedOnly => strings.categoryRuleFinishedOnly,
      CategoryRuleKind.minChapters => strings.categoryRuleMinimumValue(value),
    };
    return enabled ? description : strings.categoryRuleDisabled(description);
  }
}

extension CategoryRuleMessage on CategoryRuleIssue {
  String message(AppStrings strings) => switch (this) {
    CategoryRuleIssue.keyword => strings.categoryRuleKeyword,
    CategoryRuleIssue.threshold => strings.categoryRuleThreshold,
    CategoryRuleIssue.value => strings.categoryRuleValue,
    CategoryRuleIssue.conflict => strings.categoryRuleConflict,
    CategoryRuleIssue.full => strings.categoryRuleFull,
    CategoryRuleIssue.membershipLimit => strings.categoryRuleMembershipLimit,
  };
}
