part of 'app_strings.dart';

extension WorkflowStrings on AppStrings {
  String get repositoryOpen =>
      _text('workflow.repositoryOpen', 'Open repository');
  String get repositoryEdit =>
      _text('workflow.repositoryEdit', 'Edit repository');
  String get repositoryDisable =>
      _text('workflow.repositoryDisable', 'Disable repository');
  String get repositoryEnable =>
      _text('workflow.repositoryEnable', 'Enable repository');
  String get repositoryRemove =>
      _text('workflow.repositoryRemove', 'Remove repository');
  String get repositoryRemoveTitle =>
      _text('workflow.repositoryRemoveTitle', 'Remove repository?');
  String repositoryRemoveDetail(String name) => _text(
    'workflow.repositoryRemoveDetail',
    'Remove {0} from the list? Installed sources and saved books will stay on this device.',
    [name],
  );
  String get repositoryAdd => _text('workflow.repositoryAdd', 'Add repository');
  String get repositoryPublicHint => _text(
    'workflow.repositoryPublicHint',
    'Save a public HTTPS index URL without passwords or access tokens. Refresh it when you want to check for updates.',
  );
  String get repositorySave =>
      _text('workflow.repositorySave', 'Save repository');
  String get repositoryInstalled =>
      _text('workflow.repositoryInstalled', 'Source installed');
  String get repositoryEmptyHint => _text(
    'workflow.repositoryEmptyHint',
    'Save an external HTTPS repository URL to browse Rust WASM sources and check for updates.',
  );
  String get repositoryRefreshHint => _text(
    'workflow.repositoryRefreshHint',
    'Refresh a repository to check for updates. You choose which sources to install.',
  );
  String repositoryRefresh(String name) =>
      _text('workflow.repositoryRefresh', 'Refresh {0}', [name]);
  String get repositoryUnchecked =>
      _text('workflow.repositoryUnchecked', 'Never checked');
  String repositorySources(int count) => _plural(
    'workflow.repositorySources',
    count,
    const {'one': '{0} source', 'other': '{0} sources'},
  );
  String repositoryChecked(int count, String date, String time) => _text(
    'workflow.repositoryChecked',
    '{0} · {1} {2}',
    [repositorySources(count), date, time],
  );
  String get repositoryCurrent =>
      _text('workflow.repositoryCurrent', 'No matching updates');
  String repositoryReview(int count) => _text(
    'workflow.repositoryReview',
    'Review updates ({0})',
    [formatNumber(count)],
  );
  String repositoryVersions(int current, int next) => _text(
    'workflow.repositoryVersions',
    'From v{0} to v{1}',
    [current, next],
  );
  String get repositoryChanged => _text(
    'workflow.repositoryChanged',
    'This source changed. Check the update again.',
  );
  String get repositoryReviewAll =>
      _text('workflow.repositoryReviewAll', 'Review all sources');

  String get catalogLayoutFailed =>
      _text('workflow.catalogLayoutFailed', 'Could not save the layout.');
  String get catalogChanged =>
      _text('workflow.catalogChanged', 'The source changed. Open it again.');
  String get catalogFilter => _text('workflow.catalogFilter', 'Browse filter');
  String get catalogFilterDefault =>
      _text('workflow.catalogFilterDefault', 'Source default');
  String get catalogFilterHint => _text(
    'workflow.catalogFilterHint',
    'The source may ignore some choices when browsing or searching.',
  );
  String get catalogSearchHint =>
      _text('workflow.catalogSearchHint', 'Enter a book title to search.');
  String get catalogSaved => _text(
    'workflow.catalogSaved',
    'Saved to your library. Manage downloads in More.',
  );
  String get catalogOpenLibrary =>
      _text('workflow.catalogOpenLibrary', 'Open in library');
  String catalogSourceChapters(int count) => _plural(
    'workflow.catalogSourceChapters',
    count,
    const {'one': '{0} chapter at source', 'other': '{0} chapters at source'},
  );
  String get catalogRelated =>
      _text('workflow.catalogRelated', 'Find related titles');
  String get catalogCancelSelection =>
      _text('workflow.catalogCancelSelection', 'Cancel selection');
  String catalogDownload(int count) =>
      _text('workflow.catalogDownload', 'Download {0}', [formatNumber(count)]);

  String chapterPosition(int current, int total) => _text(
    'workflow.chapterPosition',
    'Chapter {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String chapterRatio(int current, int total) => _text(
    'workflow.chapterRatio',
    '{0} / {1}',
    [formatNumber(current), formatNumber(total)],
  );

  String get migrationUndoTitle =>
      _text('workflow.migrationUndoTitle', 'Undo migration?');
  String get migrationUndoDetail => _text(
    'workflow.migrationUndoDetail',
    'Restore the previous source links. Added chapters, downloads, bookmarks and notes stay in your library. Any pending downloads for this book will stop.',
  );
  String get migrationReview =>
      _text('workflow.migrationReview', 'Review chapters');
  String legacySourceSuggestion(String name) => _text(
    'workflow.legacySourceSuggestion',
    'Review the original IReader link with {0}',
    [name],
  );
  String get migrationFind => _text('workflow.migrationFind', 'Find book');
  String get migrationUndo => _text('workflow.migrationUndo', 'Undo migration');
  String get migrationNoSources => _text(
    'workflow.migrationNoSources',
    'Install or enable a searchable source in Extensions first.',
  );
  String get migrationNone => _text('workflow.migrationNone', 'No books found');
  String migrationSummary(int matched, int unmatched, int added) => _text(
    'workflow.migrationSummary',
    '{0} matched · {1} unmatched · {2} new',
    [formatNumber(matched), formatNumber(unmatched), formatNumber(added)],
  );
  String get migrationDetails => _text(
    'workflow.migrationDetails',
    'Tap a chapter to change its match. Unmatched chapters keep their local text, notes and progress. Pending downloads for this book will stop.',
  );
  String migrationNotes(int count) => _plural(
    'workflow.migrationNotes',
    count,
    const {'one': '{0} note', 'other': '{0} notes'},
  );
  String get migrationUnmatched =>
      _text('workflow.migrationUnmatched', 'No match');
  String migrationMatched(String title) =>
      _text('workflow.migrationMatched', 'Matched with {0}', [title]);
  String get migrationAutomatic =>
      _text('workflow.migrationAutomatic', 'Automatic match');
  String get migrationKeep => _text('workflow.migrationKeep', 'Keep unmatched');
  String get migrationAssigned =>
      _text('workflow.migrationAssigned', 'Already assigned');

  String get activityClearTitle =>
      _text('workflow.activityClearTitle', 'Clear history?');
  String get activityRemoveTitle =>
      _text('workflow.activityRemoveTitle', 'Remove from history?');
  String get activityClearDetail => _text(
    'workflow.activityClearDetail',
    'This clears reading history for all books. Progress and bookmarks stay on your device.',
  );
  String activityRemoveDetail(String title) => _text(
    'workflow.activityRemoveDetail',
    'Clear the reading history for “{0}”? Your progress is kept.',
    [title],
  );
  String get activityFailed =>
      _text('workflow.activityFailed', 'Could not update history.');
  String get activityClear => _text('workflow.activityClear', 'Clear history');
  String get activityNoHistory =>
      _text('workflow.activityNoHistory', 'No reading history');
  String get activityNoUpdates =>
      _text('workflow.activityNoUpdates', 'No recent updates');
  String get activityUpdatesHint => _text(
    'workflow.activityUpdatesHint',
    'New chapters added to your library will appear here.',
  );
  String get activityMore => _text('workflow.activityMore', 'Load more');
  String get activityUnavailable =>
      _text('workflow.activityUnavailable', 'Text unavailable');
  String get activityRemove =>
      _text('workflow.activityRemove', 'Remove from history');
  String get activityChapterFailed =>
      _text('workflow.activityChapterFailed', 'Could not update this chapter.');
  String get activityFilterCategory =>
      _text('workflow.activityFilterCategory', 'Filter by category');
  String get activityAllCategories =>
      _text('workflow.activityAllCategories', 'All categories');
  String get activityFilteredUpdatesHint => _text(
    'workflow.activityFilteredUpdatesHint',
    'No recent chapter updates match this category.',
  );
  String get activityDownloadUpdates =>
      _text('workflow.activityDownloadUpdates', 'Download all updates');
  String get activityClearUpdates =>
      _text('workflow.activityClearUpdates', 'Clear updates');
  String get activityClearUpdatesTitle =>
      _text('workflow.activityClearUpdatesTitle', 'Clear updates?');
  String get activityClearUpdatesDetail => _text(
    'workflow.activityClearUpdatesDetail',
    'This clears the updates feed. Books, chapters, offline text, bookmarks and reading progress stay on your device.',
  );
  String get activityUpdatesClearFailed =>
      _text('workflow.activityUpdatesClearFailed', 'Could not clear updates.');
  String get activitySearchHistory =>
      _text('workflow.activitySearchHistory', 'Search history');
  String get activityAllTime => _text('workflow.activityAllTime', 'All time');
  String get activityPast7Days =>
      _text('workflow.activityPast7Days', 'Past 7 days');
  String get activityEarlier => _text('workflow.activityEarlier', 'Earlier');
  String get activityGroupByNovel =>
      _text('workflow.activityGroupByNovel', 'Group by novel');
  String get activityRemoveChapter =>
      _text('workflow.activityRemoveChapter', 'Remove chapter');
  String get activityNoHistoryMatches =>
      _text('workflow.activityNoHistoryMatches', 'No matching history');
  String get activityFilteredHistoryHint => _text(
    'workflow.activityFilteredHistoryHint',
    'No reading history matches your current search or date filter.',
  );
  String get activityViewDetails =>
      _text('workflow.activityViewDetails', 'View details');
  String get activityGoToChapter =>
      _text('workflow.activityGoToChapter', 'Open chapter');

  String get readerExcerptCopied =>
      _text('workflow.readerExcerptCopied', 'Chapter excerpt copied to share.');
  String get readerSaveProgressFailed => _text(
    'workflow.readerSaveProgressFailed',
    'Could not save reading progress.',
  );
  String get readerPositionChanged => _text(
    'workflow.readerPositionChanged',
    'Your saved position changed. Review it when leaving the reader.',
  );
  String get readerChoosePosition => _text(
    'workflow.readerChoosePosition',
    'Which position do you want to save?',
  );
  String readerComparePosition(
    int savedChapter,
    int savedPercent,
    int chapter,
    int percent,
  ) => _text(
    'workflow.readerComparePosition',
    'The library has chapter {0} at {1}. You are at chapter {2}, {3}.',
    [
      formatNumber(savedChapter),
      readerProgressPercent(savedPercent),
      formatNumber(chapter),
      readerProgressPercent(percent),
    ],
  );
  String readerRetryPosition(int chapter, int percent) => _text(
    'workflow.readerRetryPosition',
    'Try saving chapter {0} at {1} again, or leave without saving.',
    [formatNumber(chapter), readerProgressPercent(percent)],
  );
  String get readerKeepSaved =>
      _text('workflow.readerKeepSaved', 'Keep saved position');
  String get readerUseCurrent =>
      _text('workflow.readerUseCurrent', 'Use current position');
  String get readerLeaveUnsaved =>
      _text('workflow.readerLeaveUnsaved', 'Leave without saving');
  String get readerBookmarkFailed =>
      _text('workflow.readerBookmarkFailed', 'Could not update bookmark.');
  String get readerRemoveBookmark =>
      _text('workflow.readerRemoveBookmark', 'Remove bookmark');
  String get readerBookmarkChapter =>
      _text('workflow.readerBookmarkChapter', 'Bookmark chapter');
  String get readerReloadChapter =>
      _text('workflow.readerReloadChapter', 'Reload chapter');
  String get readerActions => _text('workflow.readerActions', 'Reader actions');
  String readerShowControls(String title) => _text(
    'workflow.readerShowControls',
    'Show reading controls for {0}',
    [title],
  );
  String get readerSearchChapter =>
      _text('workflow.readerSearchChapter', 'Search in chapter');
  String get readerShareChapter =>
      _text('workflow.readerShareChapter', 'Share chapter');
  String readerProgressPercent(int value) =>
      _text('workflow.readerProgressPercent', '{0}%', [formatNumber(value)]);

  String transferRange(int total) => _text(
    'workflow.transferRange',
    'Chapters {0}–{1}',
    [formatNumber(1), formatNumber(total)],
  );
  String transferRetain(int count) => _text(
    'workflow.transferRetain',
    '{0} · Downloaded\n\nBookmarks and reading progress stay in your library.',
    [bookCount(count)],
  );

  String setupPosition(int current, int total) => _text(
    'workflow.setupPosition',
    'Page {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String get setupStorageChoice => _text(
    'workflow.setupStorageChoice',
    'Choose a folder for local backups or use app storage. Your books and reading progress stay in private app storage.',
  );
  String get setupPrivateStorage => _text(
    'workflow.setupPrivateStorage',
    'Your books and reading progress stay in private app storage.',
  );
  String get setupFolderFailed => _text(
    'workflow.setupFolderFailed',
    'Could not access that folder. Try another folder or use app storage.',
  );
  String get setupStorageFailed => _text(
    'workflow.setupStorageFailed',
    'Could not save your storage choice. Please try again.',
  );
  String get setupOffline => _text(
    'workflow.setupOffline',
    'No account is needed. Setup won’t upload your reading history or translations.',
  );
  String get setupSaveFailed => _text(
    'workflow.setupSaveFailed',
    'Could not save your setup. Please try again.',
  );
  String get workflowFilterTooLong => _text(
    'workflow.filterTooLong',
    'Shorten this filter to 256 bytes or less.',
  );
  String get workflowUpdateSelectionLimit => _text(
    'workflow.updateSelectionLimit',
    'Select up to 5,000 chapters at once.',
  );
  String get workflowUpdateReviewRequired => _text(
    'workflow.updateReviewRequired',
    'Update the server and refresh the chapter list before editing this selection.',
  );
  String get workflowUpdateSelectionChanged => _text(
    'workflow.updateSelectionChanged',
    'Some chapters changed. Review the refreshed list and select them again.',
  );
}
