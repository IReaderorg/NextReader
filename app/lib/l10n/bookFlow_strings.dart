part of 'app_strings.dart';

extension BookFlowStrings on AppStrings {
  String bookFlowReviewDestination(String account, String destination) => _text(
    'bookFlow.reviewDestination',
    'Publish as {0} on this server\n{1}',
    ['\u2068$account\u2069', '\u2066$destination\u2069'],
  );

  String get bookFlowReviewUpgrade => _text(
    'bookFlow.reviewUpgrade',
    'Update Omnira or the reader server before publishing this review.',
  );

  String get bookFlowAllFailureReasons => _text(
    'bookFlow.allFailureReasons',
    'All failure reasons',
  );

  String get bookFlowRetryableOnly => _text(
    'bookFlow.retryableOnly',
    'Retryable only',
  );

  String bookFlowVisibleFailures(int visible, int recorded) => _text(
    'bookFlow.visibleFailures',
    'Showing {0} of {1} recorded failures',
    [formatNumber(visible), formatNumber(recorded)],
  );

  String get bookFlowDeselectVisible => _text(
    'bookFlow.deselectVisible',
    'Deselect visible books',
  );

  String bookFlowShowHiddenRetries(int count) => _text(
    'bookFlow.showHiddenRetries',
    'Show hidden selections ({0})',
    [formatNumber(count)],
  );

  String bookFlowRetryVisible(int count) => _text(
    'bookFlow.retryVisible',
    'Retry visible selection ({0})',
    [formatNumber(count)],
  );

  String bookFlowCancelSelected(int count) => _text(
    'bookFlow.cancelSelected',
    'Cancel selected downloads ({0})',
    [formatNumber(count)],
  );

  String get bookFlowCancelSelectedHint => _text(
    'bookFlow.cancelSelectedHint',
    'Remove these books from the queue? Saved chapters stay on this device. If you stop, completed cancellations remain in effect.',
  );

  String get bookFlowSearchSavedQuotes => _text(
    'bookFlow.searchSavedQuotes',
    'Search saved quotes…',
  );

  String get bookFlowQuoteSearchText => _text(
    'bookFlow.quoteSearchText',
    'Choose text to search for in saved quotes',
  );

  String bookFlowSelectHistoryGroup(String label) => _text(
    'bookFlow.selectHistoryGroup',
    'Select loaded history entries for {0}',
    [label],
  );

  String bookFlowDeselectHistoryGroup(String label) => _text(
    'bookFlow.deselectHistoryGroup',
    'Deselect loaded history entries for {0}',
    [label],
  );

  String get bookFlowHistoryDateChanged => _text(
    'bookFlow.historyDateChanged',
    'The date range changed. Exit selection mode and refresh history to see the current entries.',
  );

  String get bookFlowMissingSortLast => _text(
    'bookFlow.missingSortLast',
    'Chapters without this value appear last in either direction.',
  );

  String get bookFlowSaveChapterDefaults => _text(
    'bookFlow.saveChapterDefaults',
    'Save as chapter defaults',
  );

  String get bookFlowSaveChapterDefaultsHint => _text(
    'bookFlow.saveChapterDefaultsHint',
    'Use this order and title display for books without custom settings. Filters are excluded.',
  );

  String get bookFlowUseChapterDefaults => _text(
    'bookFlow.useChapterDefaults',
    'Use defaults for this book',
  );

  String get bookFlowUseChapterDefaultsHint => _text(
    'bookFlow.useChapterDefaultsHint',
    'Remove the custom order, title display and saved filters for this book only.',
  );

  String bookFlowChapterDefaultsReview(String order, String direction, String display) => _text(
    'bookFlow.chapterDefaultsReview',
    'Sort by {0} ({1})\nShow {2}',
    [order, direction, display],
  );

  String get bookFlowChapterDefaultsSaved => _text(
    'bookFlow.chapterDefaultsSaved',
    'Chapter defaults saved.',
  );

  String get bookFlowChapterDefaultsChanged => _text(
    'bookFlow.chapterDefaultsChanged',
    'Chapter settings changed. Reopen chapter options and try again.',
  );

  String get bookFlowDrawerChanged => _text(
    'bookFlow.drawerChanged',
    'The chapter list changed. Reopen the book to see the latest chapters.',
  );

  String get bookFlowRepairWarning => _text(
    'bookFlow.repairWarning',
    'Re-downloading contacts the source and replaces the selected offline copies when the downloads succeed. Missing chapters are not included.',
  );

  String get bookFlowDownloadHint => _text(
    'bookFlow.downloadHint',
    'Only linked chapters that aren’t already saved on this device will download. Existing copies stay unchanged.',
  );

  String bookFlowEligible(int count, int total) => _text(
    'bookFlow.eligible',
    'Eligible for download: {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );

  String get bookFlowCurrentEdition => _text(
    'bookFlow.currentEdition',
    'Current edition',
  );

  String get bookFlowTargetEdition => _text(
    'bookFlow.targetEdition',
    'Replacement edition',
  );

  String get bookFlowProposedEdition => _text(
    'bookFlow.proposedEdition',
    'Proposed edition',
  );

  String get bookFlowReviewedMigration => _text(
    'bookFlow.reviewedMigration',
    'I’ve reviewed the replacement edition and chapter matches.',
  );

  String get bookFlowImportRetryHint => _text(
    'bookFlow.importRetryHint',
    'To retry, choose Import books again and select only the failed or skipped files.',
  );

  String bookFlowLibraryBook(int id, String title) => _text(
    'bookFlow.libraryBook',
    'Library book #{0} · {1}',
    [formatNumber(id), title],
  );

  String bookFlowCopyFrom(String edition) => _text(
    'bookFlow.copyFrom',
    'Copy from {0}',
    [edition],
  );

  String bookFlowChapterPair(int missing, String title, int source, String otherTitle) => _text(
    'bookFlow.chapterPair',
    'Missing chapter #{0} · {1}\nCopy from chapter #{2} · {3}',
    [formatNumber(missing), title, formatNumber(source), otherTitle],
  );

  String get bookFlowRestoreChoice => _text(
    'bookFlow.restoreChoice',
    'Review my unsaved choice',
  );

  String get bookFlowInheritHint => _text(
    'bookFlow.inheritHint',
    'Use the library schedule and its exclusions. This won’t turn on automatic updates.',
  );

  String bookFlowMinimumHours(int hours) => _text(
    'bookFlow.minimumHours',
    'At least {0} h',
    [formatNumber(hours)],
  );

  String get bookFlowJump => _text(
    'bookFlow.jump',
    'Go to chapter',
  );

  String get bookFlowSelectRange => _text(
    'bookFlow.selectRange',
    'Select range',
  );

  String get bookFlowChapterSearchHint => _text(
    'bookFlow.chapterSearchHint',
    'Search by title or original position (#12)',
  );

  String get bookFlowMissingChapter => _text(
    'bookFlow.missingChapter',
    'Missing offline text',
  );

  String get bookFlowUnmapped => _text(
    'bookFlow.unmapped',
    'No source match',
  );

  String bookFlowSelectionScope(int selected, int visible) => _text(
    'bookFlow.selectionScope',
    '{0} selected · {1} visible',
    [formatNumber(selected), formatNumber(visible)],
  );

  String get bookFlowOriginalNumber => _text(
    'bookFlow.originalNumber',
    'Original chapter number',
  );

  String get bookFlowHiddenChapter => _text(
    'bookFlow.hiddenChapter',
    'This chapter is hidden by the current search or filters.',
  );

  String get bookFlowRangeHint => _text(
    'bookFlow.rangeHint',
    'Enter original chapter numbers. The visible chapters between them will be added to your selection in the order shown.',
  );

  String bookFlowRangeCount(int count, int visible) => _text(
    'bookFlow.rangeCount',
    'In range: {0} of {1} visible',
    [formatNumber(count), formatNumber(visible)],
  );

  String bookFlowVisibleCount(int visible, int total) => _text(
    'bookFlow.visibleCount',
    'Visible chapters: {0} of {1}',
    [formatNumber(visible), formatNumber(total)],
  );

  String get bookFlowListChanged => _text(
    'bookFlow.listChanged',
    'The chapter list changed. Review the selection and try again.',
  );

  String bookFlowPreviousScope(int last) => _text(
    'bookFlow.previousScope',
    'Mark chapters 1–{0} as read in the original order? This includes unselected chapters, even if hidden.',
    [formatNumber(last)],
  );

  String get bookFlowSaveNewFile => _text(
    'bookFlow.saveNewFile',
    'Choose a new file name to keep existing copies intact.',
  );

  String get bookFlowBackupCloudScope => _text(
    'bookFlow.backupCloudScope',
    'Source packages and account credentials are excluded.',
  );

  String get bookFlowReuseSections => _text(
    'bookFlow.reuseSections',
    'Review these options again',
  );

  String get bookFlowCleanupWarning => _text(
    'bookFlow.cleanupWarning',
    'Removing offline text cannot be undone. The source may no longer offer these chapters. Local-only copies and pending repairs stay on this device.',
  );

  String bookFlowCleanupCounts(int removable, int read) => _text(
    'bookFlow.cleanupCounts',
    '{0} removable · {1} already read',
    [formatNumber(removable), formatNumber(read)],
  );

  String get bookFlowCleanupUnknown => _text(
    'bookFlow.cleanupUnknown',
    'Removal could not be confirmed. Rescan the library before trying again.',
  );

  String get bookFlowCheckBook => _text(
    'bookFlow.checkBook',
    'Check this book for new chapters',
  );

  String get bookFlowPrivateRefresh => _text(
    'bookFlow.privateRefresh',
    'Leave incognito mode to check this book for new chapters.',
  );

  String get bookFlowEditionChanged => _text(
    'bookFlow.editionChanged',
    'The book’s source or edition changed. Review the chapter list before checking again.',
  );

  String get bookFlowStoppingCheck => _text(
    'bookFlow.stoppingCheck',
    'Stopping the chapter check…',
  );

  String get bookFlowCheckEnded => _text(
    'bookFlow.checkEnded',
    'Chapter check stopped. Any chapters already saved are kept.',
  );

  String bookFlowReviewFailures(int total) => _text(
    'bookFlow.reviewFailures',
    'Review failed updates ({0})',
    [formatNumber(total)],
  );

  String bookFlowFailuresShown(int shown, int total) => _text(
    'bookFlow.failuresShown',
    'Showing the first {0} of {1} failures. Only listed books can be retried here.',
    [formatNumber(shown), formatNumber(total)],
  );

  String bookFlowRetryBook(String title) => _text(
    'bookFlow.retryBook',
    'Select {0} for retry',
    [title],
  );

  String bookFlowOpenDetails(String title) => _text(
    'bookFlow.openDetails',
    'Open book details for {0}',
    [title],
  );

  String bookFlowSelectRetryable(int count) => _text(
    'bookFlow.selectRetryable',
    'Select all eligible books ({0})',
    [formatNumber(count)],
  );

  String bookFlowRetrySelected(int count) => _text(
    'bookFlow.retrySelected',
    'Retry selected ({0})',
    [formatNumber(count)],
  );

  String get bookFlowHealthSearch => _text(
    'bookFlow.healthSearch',
    'Search issues by title or #chapter',
  );

  String bookFlowReviewRepairs(int count) => _text(
    'bookFlow.reviewRepairs',
    'Review selected ({0})',
    [formatNumber(count)],
  );

  String bookFlowHiddenRepairs(int count) => _text(
    'bookFlow.hiddenRepairs',
    'Selected outside these results: {0}',
    [formatNumber(count)],
  );

  String bookFlowRepairCap(int count) => _text(
    'bookFlow.repairCap',
    'Choose up to {0} chapters to re-download at a time.',
    [formatNumber(count)],
  );

  String bookFlowHealthScope(int visible, int repairable) => _text(
    'bookFlow.healthScope',
    'Issues shown · {0}   Eligible for re-download · {1}',
    [formatNumber(visible), formatNumber(repairable)],
  );

  String get bookFlowHealthMissing => _text(
    'bookFlow.healthMissing',
    'Chapters not downloaded are excluded from this scan and repair.',
  );

  String bookFlowRecoveryEditions(int count) => _text(
    'bookFlow.recoveryEditions',
    'Local recovery editions ({0})',
    [formatNumber(count)],
  );

  String bookFlowPickerSelected(String title) => _text(
    'bookFlow.pickerSelected',
    'Selected in this draft · {0}',
    [title],
  );

  String get bookFlowDiscardRecovery => _text(
    'bookFlow.discardRecovery',
    'Leaving discards unsaved chapter matches and selections on all pages. Chapters already copied will stay in your library.',
  );

  String get bookFlowDiscardDraft => _text(
    'bookFlow.discardDraft',
    'Discard changes',
  );

  String get bookFlowUncheckedRecovery => _text(
    'bookFlow.uncheckedRecovery',
    'Unchecked manual matches on this page will be discarded.',
  );

  String bookFlowRecoveryRange(int first, int last) => _text(
    'bookFlow.recoveryRange',
    'This batch · Chapters #{0}–#{1}',
    [formatNumber(first), formatNumber(last)],
  );

  String get bookFlowSearchBatch => _text(
    'bookFlow.searchBatch',
    'Search this batch',
  );

  String bookFlowSelectMatches(int count) => _text(
    'bookFlow.selectMatches',
    'Select all visible matches ({0})',
    [formatNumber(count)],
  );

  String bookFlowHiddenRecovery(int count) => _text(
    'bookFlow.hiddenRecovery',
    'Clear search to review hidden selections ({0})',
    [formatNumber(count)],
  );

  String get bookFlowManualMatch => _text(
    'bookFlow.manualMatch',
    'Manual match',
  );

  String bookFlowAutomaticTarget(int chapter) => _text(
    'bookFlow.automaticTarget',
    'Automatically matched to chapter #{0}. Choosing this target may change that match.',
    [formatNumber(chapter)],
  );

  String bookFlowManualTarget(int chapter) => _text(
    'bookFlow.manualTarget',
    'Assigned to chapter #{0}. Change that match first.',
    [formatNumber(chapter)],
  );

  String get bookFlowMigrationRetained => _text(
    'bookFlow.migrationRetained',
    'Kept unmatched by choice',
  );

  String bookFlowMigrationRange(int first, int last, int total) => _text(
    'bookFlow.migrationRange',
    'Rows {0}–{1} of {2}',
    [formatNumber(first), formatNumber(last), formatNumber(total)],
  );

  String get bookFlowMigrationSearch => _text(
    'bookFlow.migrationSearch',
    'Search both titles or an original chapter number (#12)',
  );

  String get bookFlowMigrationAppended => _text(
    'bookFlow.migrationAppended',
    'New chapters to append',
  );

  String get bookFlowDiscardMigration => _text(
    'bookFlow.discardMigration',
    'Your chapter matches and choices to keep chapters unmatched will be lost. The book will stay unchanged.',
  );

  String get bookFlowMigrationClear => _text(
    'bookFlow.migrationClear',
    'Clear filters to review the whole book',
  );

  String get bookFlowRuleDiscard => _text(
    'bookFlow.ruleDiscard',
    'Discard unsaved rule changes?',
  );

  String get bookFlowRuleDraft => _text(
    'bookFlow.ruleDraft',
    'Your draft',
  );

  String get bookFlowRuleCurrent => _text(
    'bookFlow.ruleCurrent',
    'Saved rule',
  );

  String get bookFlowRuleConflict => _text(
    'bookFlow.ruleConflict',
    'This rule changed. Load the latest version to compare it with your draft before saving.',
  );

  String get bookFlowRuleMissing => _text(
    'bookFlow.ruleMissing',
    'This rule is no longer available. Your draft is still shown here.',
  );

  String get bookFlowRuleReload => _text(
    'bookFlow.ruleReload',
    'Load latest rule',
  );

  String get bookFlowFilterLoadedCategories => _text(
    'bookFlow.filterLoadedCategories',
    'Filter loaded categories',
  );

  String bookFlowCategoryMatches(int matches, int loaded) => _text(
    'bookFlow.categoryMatches',
    '{0} of {1} loaded categories match',
    [formatNumber(matches), formatNumber(loaded)],
  );

  String bookFlowPendingCategories(int count) => _text(
    'bookFlow.pendingCategories',
    'Pending category changes ({0})',
    [formatNumber(count)],
  );

  String get bookFlowDiscardCategories => _text(
    'bookFlow.discardCategories',
    'Your pending category changes will be lost. Saved assignments will stay unchanged.',
  );

  String bookFlowMixedCategory(int included, int selected) => _text(
    'bookFlow.mixedCategory',
    'Already assigned to {0} of {1} selected books',
    [formatNumber(included), formatNumber(selected)],
  );

  String get bookFlowFilingChanged => _text(
    'bookFlow.filingChanged',
    'The library changed. Review your pending assignments again before applying.',
  );

  String get bookFlowSearchRules => _text(
    'bookFlow.searchRules',
    'Search categories and rules',
  );

  String get bookFlowCreateAndFile => _text(
    'bookFlow.createAndFile',
    'Creating a category adds this book to it immediately.',
  );

  String get bookFlowCategoryUnavailable => _text(
    'bookFlow.categoryUnavailable',
    'Category changed or removed. Undo this pending change to continue.',
  );

  String get bookFlowFilingAlreadySaved => _text(
    'bookFlow.filingAlreadySaved',
    'Already saved',
  );

  String get bookFlowRulesScope => _text(
    'bookFlow.rulesScope',
    'All enabled rules will add matching books to their categories. Counts show current membership. The number of new assignments is available after applying.',
  );

  String get bookFlowRulesChanged => _text(
    'bookFlow.rulesChanged',
    'The enabled rules changed. Review the updated list before applying.',
  );

  String get bookFlowFilingRetry => _text(
    'bookFlow.filingRetry',
    'Could not save your changes. Your draft is still here.',
  );

  String get bookFlowFilingRefresh => _text(
    'bookFlow.filingRefresh',
    'Membership changed. Refresh to compare your draft with the latest assignments.',
  );

  String get bookFlowFilingRefreshFailed => _text(
    'bookFlow.filingRefreshFailed',
    'Could not refresh the categories. Your draft is still here.',
  );

  String get bookFlowFilingExpired => _text(
    'bookFlow.filingExpired',
    'The book selection changed. Close this editor and select the books again.',
  );

  String bookFlowFilingCompare(int before, int now, int total) => _text(
    'bookFlow.filingCompare',
    'Previously assigned {0} of {2} · Now {1} of {2}',
    [formatNumber(before), formatNumber(now), formatNumber(total)],
  );

  String get bookFlowFilingInclude => _text(
    'bookFlow.filingInclude',
    'Add all selected books',
  );

  String get bookFlowFilingExclude => _text(
    'bookFlow.filingExclude',
    'Remove all selected books from this category',
  );

  String get bookFlowFilingReconfirm => _text(
    'bookFlow.filingReconfirm',
    'Confirm or undo each change before applying. Use Undo to clear saved or unavailable entries from this draft.',
  );

  String get bookFlowFilingConfirm => _text(
    'bookFlow.filingConfirm',
    'Keep this change',
  );

  String get bookFlowQueueStop => _text(
    'bookFlow.queueStop',
    'Stop after the current book',
  );

  String get bookFlowQueueStopping => _text(
    'bookFlow.queueStopping',
    'Stopping after this book…',
  );

  String get bookFlowQueueStopped => _text(
    'bookFlow.queueStopped',
    'Stopped. Earlier changes were kept.',
  );

  String get bookFlowQueueRestart => _text(
    'bookFlow.queueRestart',
    'Restart the queue worker for all queued books',
  );

  String get bookFlowQueueReview => _text(
    'bookFlow.queueReview',
    'Review verification or changed jobs individually.',
  );

  String bookFlowQueueProgress(int done, int total) => _text(
    'bookFlow.queueProgress',
    'Queue changes applied · {0} of {1}',
    [formatNumber(done), formatNumber(total)],
  );

  String bookFlowPauseSelected(int count) => _text(
    'bookFlow.pauseSelected',
    'Pause selected queued books ({0})',
    [formatNumber(count)],
  );

  String bookFlowPauseMatches(int count) => _text(
    'bookFlow.pauseMatches',
    'Pause matching queued books ({0})',
    [formatNumber(count)],
  );

  String bookFlowPauseQueue(int count) => _text(
    'bookFlow.pauseQueue',
    'Pause all queued books ({0})',
    [formatNumber(count)],
  );

  String bookFlowResumeSelected(int count) => _text(
    'bookFlow.resumeSelected',
    'Resume selected paused books ({0})',
    [formatNumber(count)],
  );

  String bookFlowResumeMatches(int count) => _text(
    'bookFlow.resumeMatches',
    'Resume matching paused books ({0})',
    [formatNumber(count)],
  );

  String bookFlowResumeQueue(int count) => _text(
    'bookFlow.resumeQueue',
    'Resume all paused books ({0})',
    [formatNumber(count)],
  );

  String bookFlowRetrySelectedJobs(int count) => _text(
    'bookFlow.retrySelectedJobs',
    'Retry selected failed books ({0})',
    [formatNumber(count)],
  );

  String bookFlowRetryMatches(int count) => _text(
    'bookFlow.retryMatches',
    'Retry matching failed books ({0})',
    [formatNumber(count)],
  );

  String bookFlowRetryQueue(int count) => _text(
    'bookFlow.retryQueue',
    'Retry all eligible failed books ({0})',
    [formatNumber(count)],
  );

  String bookFlowMarkedRead(int count) => _text(
    'bookFlow.markedRead',
    'Chapters marked as read · {0}',
    [formatNumber(count)],
  );

  String bookFlowMarkedUnread(int count) => _text(
    'bookFlow.markedUnread',
    'Chapters marked as unread · {0}',
    [formatNumber(count)],
  );

  String bookFlowBookmarksAdded(int count) => _text(
    'bookFlow.bookmarksAdded',
    'Chapter bookmarks added · {0}',
    [formatNumber(count)],
  );

  String bookFlowBookmarksRemoved(int count) => _text(
    'bookFlow.bookmarksRemoved',
    'Chapter bookmarks removed · {0}',
    [formatNumber(count)],
  );

  String bookFlowChapterFlagLimit(int max) => _text(
    'bookFlow.chapterFlagLimit',
    'You can change read status or bookmarks for up to {0} chapters at once. Choose a smaller range. “Mark previous” includes all earlier chapters.',
    [formatNumber(max)],
  );

  String get bookFlowOpdsSearchPage =>
      _text('bookFlow.opdsSearchPage', 'Search this page');

  String get bookFlowOpdsSaved =>
      _text('bookFlow.opdsSaved', 'Saved catalogs');

  String get bookFlowOpdsRemember =>
      _text('bookFlow.opdsRemember', 'Save current catalog address');

  String get bookFlowOpdsRememberHint => _text(
    'bookFlow.opdsRememberHint',
    'Addresses are stored on this device. Save only public HTTPS addresses without credentials, query strings or secrets.',
  );

  String get bookFlowOpdsFill => _text(
    'bookFlow.opdsFill',
    'Choose an address to fill the URL field. Press Open to connect.',
  );

  String get bookFlowOpdsNone => _text(
    'bookFlow.opdsNone',
    'No saved addresses. Open a catalog first to save its address here.',
  );

  String get bookFlowOpdsInvalid => _text(
    'bookFlow.opdsInvalid',
    'This address cannot be saved. Open a public HTTPS catalog with no sign-in or query string.',
  );

  String get bookFlowOpdsLimit => _text(
    'bookFlow.opdsLimit',
    'You can save up to 24 addresses. Remove one to save another.',
  );

  String get bookFlowOpdsChanged => _text(
    'bookFlow.opdsChanged',
    'Saved addresses changed. Review the refreshed list and try again.',
  );

  String get bookFlowOpdsUnsupported => _text(
    'bookFlow.opdsUnsupported',
    'This version cannot save catalog addresses.',
  );

  String get bookFlowOpdsStorage => _text(
    'bookFlow.opdsStorage',
    'Could not access saved addresses. Retry to reload the list.',
  );

  String get bookFlowOpdsFormat =>
      _text('bookFlow.opdsFormat', 'File format');

  String get bookFlowOpdsAllFormats =>
      _text('bookFlow.opdsAllFormats', 'All formats');

  String get bookFlowOpdsLoop => _text(
    'bookFlow.opdsLoop',
    'The next link points to a page you’ve already visited.',
  );

  String get bookFlowEpubSelected => _text(
    'bookFlow.epubSelected',
    'Export selected chapters as EPUB',
  );

  String get bookFlowEpubImages => _text(
    'bookFlow.epubImages',
    'Include illustrations',
  );

  String get bookFlowEpubSavedTranslation => _text(
    'bookFlow.epubSavedTranslation',
    'Use saved translations',
  );

  String get bookFlowEpubTextOnly => _text(
    'bookFlow.epubTextOnly',
    'Saved translations are text only.',
  );

  String get bookFlowEpubSelection => _text(
    'bookFlow.epubSelection',
    'Select 1 to 10,000 chapters to export.',
  );

  String get bookFlowEpubMissing => _text(
    'bookFlow.epubMissing',
    'Download every selected chapter or deselect unavailable chapters.',
  );

  String get bookFlowEpubImagesRequired => _text(
    'bookFlow.epubImagesRequired',
    'Include illustrations or deselect chapters that contain only pictures.',
  );

  String get bookFlowEpubTranslation => _text(
    'bookFlow.epubTranslation',
    'Choose the original text or select chapters with matching saved translations.',
  );

  String get bookFlowEpubStale => _text(
    'bookFlow.epubStale',
    'The chapters changed. Refresh the book and review your selection again.',
  );

  String get bookFlowEpubLimit => _text(
    'bookFlow.epubLimit',
    'The export is too large. Select fewer chapters or omit illustrations.',
  );

  String get bookFlowEpubUnsupported => _text(
    'bookFlow.epubUnsupported',
    'Update the app and server to export selected chapters.',
  );

  String get bookFlowEpubFailed => _text(
    'bookFlow.epubFailed',
    'Could not export these chapters. Try again or choose another destination.',
  );

  String bookFlowEpubCounts(int chapters, int images) => _text(
    'bookFlow.epubCounts',
    'Chapters · {0}   Illustrations · {1}',
    [formatNumber(chapters), formatNumber(images)],
  );

  String bookFlowShelfMatches(int count) => _text(
    'bookFlow.shelfMatches',
    'Select all includes every matching book ({0}), even off screen.',
    [formatNumber(count)],
  );

  String bookFlowShelfDropped(int count) => _text(
    'bookFlow.shelfDropped',
    'Books no longer in these results were deselected ({0}). Review your selection.',
    [formatNumber(count)],
  );

  String get bookFlowShelfChanged => _text(
    'bookFlow.shelfChanged',
    'The library view changed. Review your selection and try again.',
  );

  String bookFlowShelfUpdateMatches(int count) => _text(
    'bookFlow.shelfUpdateMatches',
    'Update all matching books ({0})',
    [formatNumber(count)],
  );

  String get bookFlowShelfStopping => _text(
    'bookFlow.shelfStopping',
    'Stopping after the current batch…',
  );

  String bookFlowShelfStopped(int count) => _text(
    'bookFlow.shelfStopped',
    'Stopped. Chapters already queued: {0}.',
    [formatNumber(count)],
  );

  String get bookFlowEpubCustomType =>
      _text('bookFlow.epubCustomType', 'Custom typography');

  String get bookFlowEpubHeadingSize =>
      _text('bookFlow.epubHeadingSize', 'Heading size');

  String get bookFlowEpubSampleTitle =>
      _text('bookFlow.epubSampleTitle', 'At dawn');

  String get bookFlowEpubSampleFirst =>
      _text('bookFlow.epubSampleFirst', 'The light crept over the hills.');

  String get bookFlowEpubSampleSecond =>
      _text('bookFlow.epubSampleSecond', 'A bird sang in the garden.');

  String get bookFlowEpubFontHint => _text(
    'bookFlow.epubFontHint',
    'The reading app chooses a matching font.',
  );

  String bookFlowEpubEm(int hundredths) => _text(
    'bookFlow.epubEm',
    '{0} em',
    [NumberFormat.decimalPattern(locale.toString()).format(hundredths / 100)],
  );

  String get bookFlowTransferScope => _text(
    'bookFlow.transferScope',
    'These options use the whole book in source order. To download filtered results, select chapters in the list.',
  );

  String bookFlowSelectedDownload(int count, int total) => _text(
    'bookFlow.selectedDownload',
    'Linked and missing from this device: {0} of {1} selected. The queue skips chapters already pending.',
    [formatNumber(count), formatNumber(total)],
  );

  String bookFlowSelectedRemoval(int count, int total) => _text(
    'bookFlow.selectedRemoval',
    'Remove offline copies for {0} of {1} selected chapters',
    [formatNumber(count), formatNumber(total)],
  );

  String get bookFlowLargeDownload => _text(
    'bookFlow.largeDownload',
    'This download may use considerable data and storage.',
  );

  String get bookFlowUnreadHidden => _text(
    'bookFlow.unreadHidden',
    'No unread chapter is visible in the current search or filters.',
  );

  String get bookFlowClearChapterScope =>
      _text('bookFlow.clearChapterScope', 'Clear search and filters');

  String get bookFlowFirstVisibleUnread => _text(
    'bookFlow.firstVisibleUnread',
    'Jump to the first unread chapter in the displayed order',
  );

  String get bookFlowChapterDates =>
      _text('bookFlow.chapterDates', 'Chapter dates');

  String get bookFlowFlagsUnavailable => _text(
    'bookFlow.flagsUnavailable',
    'Could not update chapter flags. Reload the book and try again.',
  );

  String get bookFlowActivityChanged => _text(
    'bookFlow.activityChanged',
    'The list changed. Review your selection before continuing.',
  );

  String get bookFlowImportPaused =>
      _text('bookFlow.importPaused', 'Import paused');

  String get bookFlowImportPauseAfter =>
      _text('bookFlow.importPauseAfter', 'Pause after this file');

  String get bookFlowImportPausing => _text(
    'bookFlow.importPausing',
    'Finishing this file before pausing…',
  );

  String get bookFlowImportFinish =>
      _text('bookFlow.importFinish', 'Finish now');

  String get bookFlowImportChoose => _text(
    'bookFlow.importChoose',
    'Uncheck files to skip them. You can resume here while this dialog stays open.',
  );

  String get bookFlowImportSkipped =>
      _text('bookFlow.importSkipped', 'Skipped');

  String get bookFlowFindFile =>
      _text('bookFlow.findFile', 'Filter remaining files');

  String bookFlowImportMatches(int shown, int hidden) => _text(
    'bookFlow.importMatches',
    'Shown: {0} · Selected outside these results: {1}',
    [formatNumber(shown), formatNumber(hidden)],
  );

  String get bookFlowKeepShown => _text('bookFlow.keepShown', 'Keep all shown');

  String get bookFlowSkipShown => _text('bookFlow.skipShown', 'Skip all shown');

  String get bookFlowNextFile => _text('bookFlow.nextFile', 'Next');

  String bookFlowImportNext(String file) =>
      _text('bookFlow.importNext', 'Import next: {0}', [file]);

  String bookFlowResumeImports(int count) =>
      _text('bookFlow.resumeImports', 'Resume ({0})', [formatNumber(count)]);

  String get bookFlowSeries => _text('bookFlow.series', 'Series');

  String get bookFlowPublisher => _text('bookFlow.publisher', 'Publisher');

  String get bookFlowAuthorSearch => _text(
    'bookFlow.authorSearch',
    'Search your library for this author name',
  );

  String get bookFlowAuthorMatches => _text(
    'bookFlow.authorMatches',
    'Other books with this name in the title or author field',
  );

  String get bookFlowExactAuthor => _text(
    'bookFlow.exactAuthor',
    'Matches the full author name, ignoring capitalization.',
  );

  String get bookFlowAuthorBroaden => _text(
    'bookFlow.authorBroaden',
    'Include titles and partial matches',
  );

  String get bookFlowLibraryGenres => _text(
    'bookFlow.libraryGenres',
    'Similar titles in your library by genre',
  );

  String get bookFlowPerCategory =>
      _text('bookFlow.perCategory', 'Sort and filter by category');

  String get bookFlowAllScope => _text(
    'bookFlow.allScope',
    'Categories use the settings from All until you change their sort or filters.',
  );

  String bookFlowCategoryScope(String name) => _text(
    'bookFlow.categoryScope',
    'Sort and filter changes apply only to “{0}”.',
    [name],
  );

  String get bookFlowUseAll => _text('bookFlow.useAll', 'Use All settings');

  String get bookFlowForgetViews => _text(
    'bookFlow.forgetViews',
    'Applying this change will discard custom sorting and filters for every category. All categories will use the settings from All.',
  );

  String get bookFlowResetViews => _text(
    'bookFlow.resetViews',
    'Resetting the library view will also turn off sorting and filtering by category and discard all category settings when you apply.',
  );

  String bookFlowImportRemaining(int included, int remaining) => _text(
    'bookFlow.importRemaining',
    'Selected to import: {0} of {1}',
    [formatNumber(included), formatNumber(remaining)],
  );

  String get bookFlowClearEntireFeed => _text(
    'bookFlow.clearEntireFeed',
    'Clear updates for all dates and categories',
  );

  String get bookFlowUpdatesDatesHint => _text(
    'bookFlow.updatesDatesHint',
    'Try a different date range or show updates from all dates.',
  );
}
