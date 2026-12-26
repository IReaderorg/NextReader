part of 'app_strings.dart';

extension LibraryCareStrings on AppStrings {
  String get libraryCareServerBehind => _text(
    'libraryCare.libraryCareServerBehind',
    'The saved server position is behind the saved local position.',
  );

  String get libraryCareServerAhead => _text(
    'libraryCare.libraryCareServerAhead',
    'The saved server position is ahead of the saved local position.',
  );

  String libraryCareOtherConflictChoices(int count) => _text(
    'libraryCare.libraryCareOtherConflictChoices',
    'Only this conflict will be resolved. Other unconfirmed choices will be cleared ({0}). Those conflicts will remain open.',
    [formatNumber(count)],
  );

  String get libraryCareModelUnlisted => _text(
    'libraryCare.libraryCareModelUnlisted',
    'Your current model is missing from this list. Its ID is unchanged.',
  );

  String get libraryCarePeerOutsideFilters => _text(
    'libraryCare.libraryCarePeerOutsideFilters',
    'Hidden by the previous filters',
  );

  String libraryCarePeerHiddenEarlier(int count) => _text(
    'libraryCare.libraryCarePeerHiddenEarlier',
    'Hidden selections that move you back · {0}',
    [formatNumber(count)],
  );

  String libraryCarePeerDeselectHidden(int count) => _text(
    'libraryCare.libraryCarePeerDeselectHidden',
    'Deselect hidden positions ({0})',
    [formatNumber(count)],
  );

  String libraryCareRestoreWarnings(int count) => _text(
    'libraryCare.libraryCareRestoreWarnings',
    'Restore warnings ({0})',
    [formatNumber(count)],
  );

  String get libraryCareEditReviewed => _text(
    'libraryCare.libraryCareEditReviewed',
    'Adjust selection',
  );

  String get libraryCareArchiveAdjustHint => _text(
    'libraryCare.libraryCareArchiveAdjustHint',
    'Uncheck books to skip them. You can select them again here before reviewing. Return to the results to add other books.',
  );

  String get libraryCareArchiveExcluded => _text(
    'libraryCare.libraryCareArchiveExcluded',
    'Only the books listed here are included. Missing chapters in other matching books will be skipped.',
  );

  String libraryCareChangePosition(int current, int total) => _text(
    'libraryCare.libraryCareChangePosition',
    'Block {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );

  String get libraryCareReviewChanges => _text(
    'libraryCare.libraryCareReviewChanges',
    'Review changes',
  );

  String libraryCareChangeLine(int number) => _text(
    'libraryCare.libraryCareChangeLine',
    'Line {0}',
    [formatNumber(number)],
  );

  String get libraryCareChangeInserted => _text(
    'libraryCare.libraryCareChangeInserted',
    'New text starts here.',
  );

  String get libraryCareChangeDeleted => _text(
    'libraryCare.libraryCareChangeDeleted',
    'Text removed here.',
  );

  String get libraryCareNoChangeBlocks => _text(
    'libraryCare.libraryCareNoChangeBlocks',
    'No changed blocks to show.',
  );

  String get libraryCareChangeUpgrade => _text(
    'libraryCare.libraryCareChangeUpgrade',
    'Update the reader server to review changes by line. You can still compare the full texts.',
  );

  String get libraryCareChangeFailed => _text(
    'libraryCare.libraryCareChangeFailed',
    'Could not compare these texts. Try again.',
  );

  String get libraryCareDriveModifiedDay => _text(
    'libraryCare.libraryCareDriveModifiedDay',
    'Filter by date modified',
  );

  String get libraryCareDriveClearDay => _text(
    'libraryCare.libraryCareDriveClearDay',
    'Clear date filter',
  );

  String get libraryCareDriveSelectionHidden => _text(
    'libraryCare.libraryCareDriveSelectionHidden',
    'The selected backup is outside these results.',
  );

  String get libraryCarePeerIncoming => _text(
    'libraryCare.libraryCarePeerIncoming',
    'From the other device',
  );

  String get libraryCarePeerForward => _text(
    'libraryCare.libraryCarePeerForward',
    'Applying this position would move you forward.',
  );

  String get libraryCarePeerSamePosition => _text(
    'libraryCare.libraryCarePeerSamePosition',
    'Both devices have the same reading position.',
  );

  String get libraryCarePeerRounded => _text(
    'libraryCare.libraryCarePeerRounded',
    'The difference is too small to show in whole percentages.',
  );

  String get libraryCareGlossaryAllTerms => _text(
    'libraryCare.libraryCareGlossaryAllTerms',
    'All glossary terms',
  );

  String get libraryCareGlossaryGlobalTerms => _text(
    'libraryCare.libraryCareGlossaryGlobalTerms',
    'Global terms',
  );

  String get libraryCareGlossaryOrigin => _text(
    'libraryCare.libraryCareGlossaryOrigin',
    'Filter by book or global terms',
  );

  String libraryCareGlossaryTermCount(int count) => _text(
    'libraryCare.libraryCareGlossaryTermCount',
    'Total terms · {0}',
    [formatNumber(count)],
  );

  String libraryCareGlossaryDeselectMatches(int count) => _text(
    'libraryCare.libraryCareGlossaryDeselectMatches',
    'Deselect all matching terms ({0})',
    [formatNumber(count)],
  );

  String get libraryCareGlossaryClearHidden => _text(
    'libraryCare.libraryCareGlossaryClearHidden',
    'Deselect hidden terms',
  );

  String get libraryCareEarlierFavorites => _text(
    'libraryCare.libraryCareEarlierFavorites',
    'Scroll to earlier favorites on this page',
  );

  String get libraryCareLaterFavorites => _text(
    'libraryCare.libraryCareLaterFavorites',
    'Scroll to later favorites on this page',
  );

  String get libraryCareFavoritesChanged => _text(
    'libraryCare.libraryCareFavoritesChanged',
    'Favorites changed. Refresh to see the current list.',
  );

  String get libraryCareNoLocalFavorites => _text(
    'libraryCare.libraryCareNoLocalFavorites',
    'No favorite books on this device yet.',
  );

  String libraryCareClearJobCount(int count) => _text(
    'libraryCare.libraryCareClearJobCount',
    'Clear queue records ({0})?',
    [formatNumber(count)],
  );

  String get libraryCareClearJobScope => _text(
    'libraryCare.libraryCareClearJobScope',
    'Only the records listed below will be cleared. Hidden, queued, running and interrupted tasks stay in the queue.',
  );

  String get libraryCareLegacyJobScope => _text(
    'libraryCare.libraryCareLegacyJobScope',
    'This older version clears inactive records across all books, including tasks that finish during review.',
  );

  String libraryCareHiddenJobs(int count) => _text(
    'libraryCare.libraryCareHiddenJobs',
    'Background tasks outside this view · {0}',
    [formatNumber(count)],
  );

  String get libraryCareClearJobsStale => _text(
    'libraryCare.libraryCareClearJobsStale',
    'The queue changed. Review the current tasks before clearing again.',
  );

  String get libraryCareClearJobsUpgrade => _text(
    'libraryCare.libraryCareClearJobsUpgrade',
    'Update the app and server to clear only the reviewed queue records. Individual task controls are still available.',
  );

  String get libraryCareDriveProviderOrder => _text(
    'libraryCare.libraryCareDriveProviderOrder',
    'Drive order',
  );

  String get libraryCareDriveOldest => _text(
    'libraryCare.libraryCareDriveOldest',
    'Least recently modified first',
  );

  String get libraryCareDriveLargest => _text(
    'libraryCare.libraryCareDriveLargest',
    'Largest first',
  );

  String get libraryCareDriveSmallest => _text(
    'libraryCare.libraryCareDriveSmallest',
    'Smallest first',
  );

  String get libraryCareDriveNumbers => _text(
    'libraryCare.libraryCareDriveNumbers',
    'File numbers follow the original Drive list, even after sorting or filtering.',
  );

  String get libraryCareRestoreDuplicates => _text(
    'libraryCare.libraryCareRestoreDuplicates',
    'Restore skipped existing books. If chapter text is missing, choose a backup with offline text for the same edition and review any matches. Recovery keeps existing text and reading progress.',
  );

  String get libraryCareRestoreMissing => _text(
    'libraryCare.libraryCareRestoreMissing',
    'Choose another backup with offline chapters from the same editions. Review the matches before recovering. Only empty chapters can be filled. Existing content and reading progress stay intact.',
  );

  String get libraryCarePeerRevealSelected => _text(
    'libraryCare.libraryCarePeerRevealSelected',
    'Show all selected books',
  );

  String get libraryCarePeerSameChapter => _text(
    'libraryCare.libraryCarePeerSameChapter',
    'Same chapter',
  );

  String get libraryCarePeerChapterChange => _text(
    'libraryCare.libraryCarePeerChapterChange',
    'Chapter change',
  );

  String libraryCarePeerSelectLater(int count) => _text(
    'libraryCare.libraryCarePeerSelectLater',
    'Select visible forward moves ({0})',
    [formatNumber(count)],
  );

  String libraryCarePeerClearLater(int count) => _text(
    'libraryCare.libraryCarePeerClearLater',
    'Deselect visible forward moves ({0})',
    [formatNumber(count)],
  );

  String libraryCarePeerHidden(int count) => _text(
    'libraryCare.libraryCarePeerHidden',
    'Selected outside the filtered results · {0}',
    [formatNumber(count)],
  );

  String get libraryCareRuleSelection => _text(
    'libraryCare.libraryCareRuleSelection',
    'Select rules',
  );

  String libraryCareRuleReviewEnable(int count) => _text(
    'libraryCare.libraryCareRuleReviewEnable',
    'Review enabling · {0}',
    [formatNumber(count)],
  );

  String libraryCareRuleReviewDisable(int count) => _text(
    'libraryCare.libraryCareRuleReviewDisable',
    'Review disabling · {0}',
    [formatNumber(count)],
  );

  String get libraryCareRuleSelectionUpgrade => _text(
    'libraryCare.libraryCareRuleSelectionUpgrade',
    'Update the server to change several rules at once. You can still change individual rules.',
  );

  String get libraryCareGlossaryReviewHint => _text(
    'libraryCare.libraryCareGlossaryReviewHint',
    'Review a private upload of glossary terms, translations, notes and book titles.',
  );

  String get libraryCareGlossarySearch => _text(
    'libraryCare.libraryCareGlossarySearch',
    'Search terms, translations, books or notes',
  );

  String get libraryCareGlossaryReviewSelected => _text(
    'libraryCare.libraryCareGlossaryReviewSelected',
    'Review selection',
  );

  String get libraryCareGlossaryConsent => _text(
    'libraryCare.libraryCareGlossaryConsent',
    'Upload only the terms below to this account? Translations, notes and book titles are included. Entries stay private. A blank note clears the synced note.',
  );

  String get libraryCareGlossaryUpgrade => _text(
    'libraryCare.libraryCareGlossaryUpgrade',
    'Update the server to choose individual terms. This version can only upload the entire glossary. A blank note clears the synced note.',
  );

  String get libraryCareGlossaryUploadAll => _text(
    'libraryCare.libraryCareGlossaryUploadAll',
    'Upload entire glossary',
  );

  String get libraryCareSavedGlossary => _text(
    'libraryCare.libraryCareSavedGlossary',
    'Saved glossary',
  );

  String libraryCareGlossaryTotal(int count) => _text(
    'libraryCare.libraryCareGlossaryTotal',
    'All terms to upload · {0}',
    [formatNumber(count)],
  );

  String get libraryCareGlossaryScope => _text(
    'libraryCare.libraryCareGlossaryScope',
    'Choose terms from all books. Filters keep your selection. You can include disabled terms. Their enabled or disabled status stays on this device.',
  );

  String get libraryCareOwnedBadges => _text(
    'libraryCare.libraryCareOwnedBadges',
    'Owned badges',
  );

  String get libraryCareTrackerLastKnown => _text(
    'libraryCare.libraryCareTrackerLastKnown',
    'Last known tracker values',
  );

  String get libraryCareTrackerRestore => _text(
    'libraryCare.libraryCareTrackerRestore',
    'Restore last known tracker values',
  );

  String get libraryCareTrackerUnsupported => _text(
    'libraryCare.libraryCareTrackerUnsupported',
    'This tracker cannot accept the saved status. Choose a supported status.',
  );

  String get libraryCareTrackerDiscardHint => _text(
    'libraryCare.libraryCareTrackerDiscardHint',
    'These changes have not been sent. Choose Cancel to keep editing.',
  );

  String get libraryCarePeerEarlier => _text(
    'libraryCare.libraryCarePeerEarlier',
    'Applying this position would move you back.',
  );

  String libraryCarePeerEarlierCount(int count) => _text(
    'libraryCare.libraryCarePeerEarlierCount',
    'Moves to an earlier position ({0})',
    [formatNumber(count)],
  );

  String get libraryCareCopyRule => _text(
    'libraryCare.libraryCareCopyRule',
    'Make a copy',
  );

  String get libraryCareCopyRuleHint => _text(
    'libraryCare.libraryCareCopyRuleHint',
    'Change what the rule matches or where it applies. Save adds a new rule and keeps the original.',
  );

  String get libraryCareRuleCopySaved => _text(
    'libraryCare.libraryCareRuleCopySaved',
    'Copy saved in the selected scope.',
  );

  String get libraryCareExactChapters => _text(
    'libraryCare.libraryCareExactChapters',
    'Exact chapter count',
  );

  String get libraryCareRecoveryCountError => _text(
    'libraryCare.libraryCareRecoveryCountError',
    'Enter a whole number or 0 for books pending migration.',
  );

  String get libraryCareQuoteSaveImage => _text(
    'libraryCare.libraryCareQuoteSaveImage',
    'Save image',
  );

  String get libraryCareQuotePngHint => _text(
    'libraryCare.libraryCareQuotePngHint',
    'Save the card shown above as a PNG on this device.',
  );

  String get libraryCareQuotePngReady => _text(
    'libraryCare.libraryCareQuotePngReady',
    'Image ready. Select Save PNG to download it.',
  );

  String get libraryCareQuoteDownloadStarted => _text(
    'libraryCare.libraryCareQuoteDownloadStarted',
    'Image download requested',
  );

  String get libraryCareRuleSavedOutside => _text(
    'libraryCare.libraryCareRuleSavedOutside',
    'Rule saved. The list changed, so the saved entry could not be located in this scope.',
  );

  String get libraryCareRuleSavedHidden => _text(
    'libraryCare.libraryCareRuleSavedHidden',
    'Rule saved. Your current filters hide it.',
  );

  String libraryCareMatchedTotals(String books, String chapters) => _text(
    'libraryCare.libraryCareMatchedTotals',
    'Matching books · {0}\nMissing chapters in these books · {1}',
    [books, chapters],
  );

  String get libraryCareSelectedBooks => _text(
    'libraryCare.libraryCareSelectedBooks',
    'Selected books only',
  );

  String get libraryCareReturnToMatches => _text(
    'libraryCare.libraryCareReturnToMatches',
    'Back to results',
  );

  String get libraryCareExactTitle => _text(
    'libraryCare.libraryCareExactTitle',
    'Exact title',
  );

  String get libraryCareExactMissing => _text(
    'libraryCare.libraryCareExactMissing',
    'Exact missing chapter count',
  );

  String get libraryCareCountError => _text(
    'libraryCare.libraryCareCountError',
    'Enter a whole number greater than zero.',
  );

  String libraryCareSelectMatches(int count) => _text(
    'libraryCare.libraryCareSelectMatches',
    'Select all matching books ({0})',
    [formatNumber(count)],
  );

  String libraryCareDeselectMatches(int count) => _text(
    'libraryCare.libraryCareDeselectMatches',
    'Deselect all matching books ({0})',
    [formatNumber(count)],
  );

  String libraryCarePreviewNumber(int number) => _text(
    'libraryCare.libraryCarePreviewNumber',
    'Preview item {0}',
    [formatNumber(number)],
  );

  String get libraryCareFindSavedText => _text(
    'libraryCare.libraryCareFindSavedText',
    'Find in saved translation',
  );

  String libraryCareSavedAt(String date, String time) => _text(
    'libraryCare.libraryCareSavedAt',
    'Saved {0} · {1}',
    [date, time],
  );

  String get libraryCareOpenSavedCopy => _text(
    'libraryCare.libraryCareOpenSavedCopy',
    'Open current saved translation',
  );

  String get libraryCareSavedUnavailable => _text(
    'libraryCare.libraryCareSavedUnavailable',
    'This copy changed, was removed or no longer matches the original chapter. Return to the updated list of saved chapters.',
  );

  String get libraryCarePackNotListed => _text(
    'libraryCare.libraryCarePackNotListed',
    'No installed pack listed for this code',
  );

  String get libraryCarePackSource => _text(
    'libraryCare.libraryCarePackSource',
    'Use as source',
  );

  String get libraryCarePackTarget => _text(
    'libraryCare.libraryCarePackTarget',
    'Use as target',
  );

  String get libraryCareReviewRetry => _text(
    'libraryCare.libraryCareReviewRetry',
    'Review and retry sync',
  );

  String get libraryCarePersonalLocalOnly => _text(
    'libraryCare.libraryCarePersonalLocalOnly',
    'Personal sync is off. Your books and edits stay on this device.',
  );

  String libraryCareReviewCount(String shown, String total) => _text(
    'libraryCare.libraryCareReviewCount',
    'Matching {0} of {1}',
    [shown, total],
  );

  String libraryCareReviewPosition(String current, String total) => _text(
    'libraryCare.libraryCareReviewPosition',
    '{0} of {1}',
    [current, total],
  );

  String libraryCareReviewRange(String first, String last, String total) => _text(
    'libraryCare.libraryCareReviewRange',
    '{0}–{1} of {2}',
    [first, last, total],
  );

  String get libraryCareReviewDecision => _text(
    'libraryCare.libraryCareReviewDecision',
    'Review choice',
  );

  String get libraryCareNoPosition => _text(
    'libraryCare.libraryCareNoPosition',
    'Position unavailable',
  );

  String get libraryCareConflictResolved => _text(
    'libraryCare.libraryCareConflictResolved',
    'Conflict resolved on this device. Nothing was sent.',
  );

  String get libraryCareDismissConflict => _text(
    'libraryCare.libraryCareDismissConflict',
    'Dismiss conflict',
  );

  String get libraryCareLegacyQueue => _text(
    'libraryCare.libraryCareLegacyQueue',
    'This older record has no usable position. Keeping it in the queue blocks sync until you queue a fresh snapshot.',
  );

  String get libraryCareLegacyDismiss => _text(
    'libraryCare.libraryCareLegacyDismiss',
    'Remove this older conflict only. Your reading position stays unchanged.',
  );

  String get libraryCareApplyLocal => _text(
    'libraryCare.libraryCareApplyLocal',
    'Queue the current position on this device for the next sync. It may have changed since this comparison was saved. Nothing is sent now.',
  );

  String get libraryCareApplyRemote => _text(
    'libraryCare.libraryCareApplyRemote',
    'Replace the position and last read time on this device with the saved server values shown here. This does not fetch a newer copy.',
  );

  String get libraryCareQueueScope => _text(
    'libraryCare.libraryCareQueueScope',
    'Sync includes all queued changes, even those hidden by filters. Review each unresolved conflict separately.',
  );

  String get libraryCareReplaceQueue => _text(
    'libraryCare.libraryCareReplaceQueue',
    'A new snapshot can replace queued entries with current reading positions. Unresolved conflicts stay available for review. Nothing is sent now.',
  );

  String get libraryCareDiscardComment => _text(
    'libraryCare.libraryCareDiscardComment',
    'Signing out will discard your unsent profile comment.',
  );

  String libraryCareRankingMatches(String matches, String total) => _text(
    'libraryCare.libraryCareRankingMatches',
    '{0} matches out of {1} loaded entries',
    [matches, total],
  );

  String get libraryCareRankingSearch => _text(
    'libraryCare.libraryCareRankingSearch',
    'Search loaded rankings by name or rank',
  );

  String get libraryCareCommentSearch => _text(
    'libraryCare.libraryCareCommentSearch',
    'Search loaded comments by name or text',
  );

  String get libraryCareCommentEmpty => _text(
    'libraryCare.libraryCareCommentEmpty',
    'No loaded comments match your search.',
  );

  String get libraryCareCommentRetry => _text(
    'libraryCare.libraryCareCommentRetry',
    'Refresh the comments to see if yours appeared before posting again.',
  );

  String libraryCareCommentLikes(int likes) => _text(
    'libraryCare.libraryCareCommentLikes',
    'Likes · {0}',
    [formatNumber(likes)],
  );

  String libraryCareRuleMatches(String shown, String total) => _text(
    'libraryCare.ruleMatches',
    'Showing {0} of {1} entries in this list',
    [shown, total],
  );

  String get libraryCareSavedOutput => _text(
    'libraryCare.libraryCareSavedOutput',
    'Saved rules',
  );

  String get libraryCareDraftOutput => _text(
    'libraryCare.libraryCareDraftOutput',
    'With your edits',
  );

  String get libraryCareSameOutput => _text(
    'libraryCare.libraryCareSameOutput',
    'Your edits make no difference to this sample.',
  );

  String get libraryCareEnterSample => _text(
    'libraryCare.libraryCareEnterSample',
    'Enter some sample text to preview.',
  );

  String get libraryCareRuleSearch => _text(
    'libraryCare.libraryCareRuleSearch',
    'Search text, replacements or notes',
  );

  String get libraryCareRuleRemoved => _text(
    'libraryCare.libraryCareRuleRemoved',
    'This rule is no longer in this list. You can still copy your draft.',
  );

  String get libraryCareRuleResumeHint => _text(
    'libraryCare.libraryCareRuleResumeHint',
    'Compare the latest saved rules with your draft. Continuing keeps your edits. Saving later applies them to the updated list.',
  );

  String get libraryCareSavedRule => _text(
    'libraryCare.libraryCareSavedRule',
    'Saved rule',
  );

  String get libraryCareRuleDraft => _text(
    'libraryCare.libraryCareRuleDraft',
    'Your draft',
  );

  String get libraryCareResumeRule => _text(
    'libraryCare.libraryCareResumeRule',
    'Continue editing',
  );

  String get libraryCareDavRestart => _text(
    'libraryCare.libraryCareDavRestart',
    'Enter the address again',
  );

  String get libraryCareDavChecked => _text(
    'libraryCare.libraryCareDavChecked',
    'I checked the remote folder',
  );

  String get libraryCareDrivePrivate => _text(
    'libraryCare.libraryCareDrivePrivate',
    'Unlock protected content and leave incognito mode to manage Drive backups.',
  );

  String get libraryCareDriveOnlyCopy => _text(
    'libraryCare.libraryCareDriveOnlyCopy',
    'This is the only backup listed in this Drive app folder.',
  );

  String get libraryCareDriveSafety => _text(
    'libraryCare.libraryCareDriveSafety',
    'Before deleting, make sure you have another copy you can restore.',
  );

  String get libraryCareDriveCompare => _text(
    'libraryCare.libraryCareDriveCompare',
    'Compare recent previews',
  );

  String get libraryCareDriveCounts => _text(
    'libraryCare.libraryCareDriveCounts',
    'Close a preview without restoring to compare counts for up to two files here. Counts may change. Preview again before restoring.',
  );

  String get libraryCareDriveFilter => _text(
    'libraryCare.libraryCareDriveFilter',
    'Filter by file name or ID',
  );

  String get libraryCareDriveOrder => _text(
    'libraryCare.libraryCareDriveOrder',
    'Most recently modified first',
  );

  String get libraryCareSearchReceipts => _text(
    'libraryCare.libraryCareSearchReceipts',
    'Search recent posts',
  );

  String get discordPublicPrompt => _text(
    'libraryCare.discordPublicPrompt',
    'Generation prompt included in the public post',
  );

  String get discordOmittedPrompt => _text(
    'libraryCare.discordOmittedPrompt',
    'The generation prompt is excluded from this post.',
  );

  String get discordLocalDescription => _text(
    'libraryCare.discordLocalDescription',
    'The recent-post description is not sent as a separate field.',
  );

  String get discordArtCaption => _text(
    'libraryCare.discordArtCaption',
    'The server labels character art as generated, including images you pick.',
  );

  String get libraryCareArchiveAll => _text(
    'libraryCare.libraryCareArchiveAll',
    'Individual book selection is unavailable. Recovery will include all matching books in this archive.',
  );

  String libraryCareArchiveSelection(int books, int chapters) => _text(
    'libraryCare.archiveSelection',
    'Selected books · {0}\nChapters to recover · {1}',
    [formatNumber(books), formatNumber(chapters)],
  );

  String get libraryCareArchivePrivate => _text(
    'libraryCare.libraryCareArchivePrivate',
    'Exit incognito mode and unlock restricted content to review book titles.',
  );

  String libraryCareArchiveChapters(int chapters) => _text(
    'libraryCare.libraryCareArchiveChapters',
    'Chapters with recoverable text · {0}',
    [formatNumber(chapters)],
  );

  String libraryCareEditionRange(
    String first,
    String last,
    String matches,
    String total,
  ) => _text(
    'libraryCare.editionRange',
    'Showing {0}–{1} of {2} matches · {3} editions in total',
    [first, last, matches, total],
  );

  String libraryCareEditionLanguage(String language) => _text(
    'libraryCare.editionLanguage',
    'Community results · {0}',
    [language],
  );

  String libraryCareShareNew(String destination) => _text(
    'libraryCare.shareNew',
    'Publish the full new translation and the details below publicly on {0}? Only continue if you have the right to share it.',
    [destination],
  );

  String get libraryCareEditionSearch => _text(
    'libraryCare.libraryCareEditionSearch',
    'Search by contributor, language or engine',
  );

  String get libraryCareReadEdition => _text(
    'libraryCare.libraryCareReadEdition',
    'Read full translation',
  );

  String get libraryCareCompareEditions => _text(
    'libraryCare.libraryCareCompareEditions',
    'Compare with saved translation',
  );

  String get libraryCareNoContributor => _text(
    'libraryCare.libraryCareNoContributor',
    'No contributor name will be sent.',
  );

  String get libraryCarePublicationData => _text(
    'libraryCare.libraryCarePublicationData',
    'The server also receives fingerprints of the book and original text, language codes, an engine identifier and file sizes.',
  );

  String get libraryCarePreviousEdition => _text(
    'libraryCare.libraryCarePreviousEdition',
    'The copy currently saved on this device will not be published.',
  );

  String recoveryConnectedAccount(String provider) => _text(
    'libraryCare.recoveryConnectedAccount',
    'Linked account · {0}',
    [provider],
  );

  String recoverySelectedCounts(int added, int pending) => _text(
    'libraryCare.recoverySelectedCounts',
    'Books to add · {0}\nPending migration · {1}',
    [formatNumber(added), formatNumber(pending)],
  );

  String recoveryBookChapters(int chapters, int downloaded) => _text(
    'libraryCare.recoveryBookChapters',
    'Chapters · {0}   Downloaded · {1}',
    [formatNumber(chapters), formatNumber(downloaded)],
  );

  String get recoveryReviewSelection => _text(
    'libraryCare.recoveryReviewSelection',
    'Review selected books',
  );

  String get recoveryPendingMigration => _text(
    'libraryCare.recoveryPendingMigration',
    'Pending migration',
  );

  String get recoverySharedAccount => _text(
    'libraryCare.recoverySharedAccount',
    'Personal Supabase with community sign-in',
  );

  String recoveryHiddenSelected(int count) => _text(
    'libraryCare.recoveryHiddenSelected',
    'Selected outside this search · {0}',
    [formatNumber(count)],
  );

  String libraryCarePriorProgress(String done, String total) => _text(
    'libraryCare.priorProgress',
    'Previously translated {0} of {1} parts',
    [done, total],
  );

  String get libraryCareRetryJob => _text(
    'libraryCare.libraryCareRetryJob',
    'Retry the existing translation request using the settings shown below.',
  );

  String get libraryCareFreshJob => _text(
    'libraryCare.libraryCareFreshJob',
    'Review the current settings. A new request will use the downloaded chapter and may restart partial work.',
  );

  String get libraryCareBatchScope => _text(
    'libraryCare.libraryCareBatchScope',
    'Only the chapters listed here are selected. Chapters already queued or running will be skipped.',
  );

  String get libraryCareCheckJob => _text(
    'libraryCare.libraryCareCheckJob',
    'Check progress',
  );

  String get libraryCareJobSearch => _text(
    'libraryCare.libraryCareJobSearch',
    'Search queue by title or chapter number',
  );

  String get libraryCareFailedJobs => _text(
    'libraryCare.libraryCareFailedJobs',
    'Failed',
  );

  String get libraryCareReviewJob => _text(
    'libraryCare.libraryCareReviewJob',
    'Review chapter',
  );

  String get libraryCarePauseJobs => _text(
    'libraryCare.libraryCarePauseJobs',
    'Pause all books',
  );

  String get libraryCareResumeJobs => _text(
    'libraryCare.libraryCareResumeJobs',
    'Resume all books',
  );

  String libraryCareRecoverySample(String count) => _text(
    'libraryCare.recoverySample',
    'Showing {0} sample titles. Recovery applies to all missing books in the preview.',
    [count],
  );

  String get libraryCareQueuedEdits => _text(
    'libraryCare.libraryCareQueuedEdits',
    'Queued changes',
  );

  String get libraryCareConflicts => _text(
    'libraryCare.libraryCareConflicts',
    'Conflicts',
  );

  String get libraryCareQueueFailed => _text(
    'libraryCare.libraryCareQueueFailed',
    'Failed attempts',
  );

  String get libraryCareQueuePrivate => _text(
    'libraryCare.libraryCareQueuePrivate',
    'Unlock and leave incognito mode to review or sync reading positions.',
  );

  String get libraryCarePersonalPending => _text(
    'libraryCare.libraryCarePersonalPending',
    'This device has pending edits. The list shows what can sync. Individual changes are unavailable.',
  );

  String get libraryCarePersonalReview => _text(
    'libraryCare.libraryCarePersonalReview',
    'Review selected sync content',
  );

  String get libraryCarePersonalChoices => _text(
    'libraryCare.libraryCarePersonalChoices',
    'Sync exchanges selected data for matching books. Recovery only adds missing books and keeps pending local edits.',
  );

  String get libraryCareRecoveryAgain => _text(
    'libraryCare.libraryCareRecoveryAgain',
    'Request a fresh preview before adding books.',
  );

  String get libraryCarePersonalNoAreas => _text(
    'libraryCare.libraryCarePersonalNoAreas',
    'No content selected',
  );

  String get libraryCarePersonalUnsaved => _text(
    'libraryCare.libraryCarePersonalUnsaved',
    'Unsaved sync selection',
  );

  String get libraryCareTrackingRead => _text(
    'libraryCare.libraryCareTrackingRead',
    'The entry was refreshed. Retry loading the saved details on this device. Your edits are still here.',
  );

  String get libraryCareTrackingReload => _text(
    'libraryCare.libraryCareTrackingReload',
    'Reload saved details',
  );

  String get libraryCareTrackingSuccess => _text(
    'libraryCare.libraryCareTrackingSuccess',
    'Update succeeded',
  );

  String get libraryCareTrackingFailed => _text(
    'libraryCare.libraryCareTrackingFailed',
    'Update failed',
  );

  String get libraryCareTrackingFailures => _text(
    'libraryCare.libraryCareTrackingFailures',
    'Failed attempts',
  );

  String get libraryCareTrackingHistoryHint => _text(
    'libraryCare.libraryCareTrackingHistoryHint',
    'The log does not identify individual books. To review a book, select its account under Manual sync.',
  );

  String get libraryCareTrackingDraft => _text(
    'libraryCare.libraryCareTrackingDraft',
    'Unsaved sync settings',
  );

  String get libraryCareTrackingDiscard => _text(
    'libraryCare.libraryCareTrackingDiscard',
    'Discard changes',
  );

  String get libraryCarePreviewEnabled => _text(
    'libraryCare.libraryCarePreviewEnabled',
    'Preview enabled rules',
  );

  String get libraryCareRuleOnly => _text(
    'libraryCare.libraryCareRuleOnly',
    'This rule only',
  );

  String get libraryCareRuleSet => _text(
    'libraryCare.libraryCareRuleSet',
    'Enabled rules',
  );

  String get libraryCareGlossaryPass => _text(
    'libraryCare.libraryCareGlossaryPass',
    'Preview the input to translation after enabled filters, replacements and glossary terms run in order. Nothing is saved or sent.',
  );

  String get libraryCareCleanupPass => _text(
    'libraryCare.libraryCareCleanupPass',
    'Apply enabled replacements and filters in order. This local preview saves and sends nothing.',
  );

  String get libraryCareGlobalRules => _text(
    'libraryCare.libraryCareGlobalRules',
    'Global rules only',
  );

  String get libraryCareBookRules => _text(
    'libraryCare.libraryCareBookRules',
    'Global and selected book rules',
  );

  String get libraryCareDraftIncluded => _text(
    'libraryCare.libraryCareDraftIncluded',
    'Includes your unsaved edits.',
  );

  String get libraryCareDraftSkipped => _text(
    'libraryCare.libraryCareDraftSkipped',
    'This rule is disabled and will be skipped.',
  );

  String get libraryCareSampleLimit => _text(
    'libraryCare.libraryCareSampleLimit',
    'Edit rejected. The sample must fit within 8,192 UTF-8 bytes.',
  );

  String get mlKitPackGone => _text(
    'libraryCare.mlKitPackGone',
    'This language pack is no longer listed. No removal was requested.',
  );

  String mlKitRemove(String language) =>
      _text('libraryCare.mlKitRemove', 'Remove the {0} pack?', [language]);

  String mlKitRemoved(String language) =>
      _text('libraryCare.mlKitRemoved', 'Removed the {0} pack.', [language]);

  String get mlKitInstalled => _text(
    'libraryCare.mlKitInstalled',
    'Installed language packs',
  );

  String get mlKitShared => _text(
    'libraryCare.mlKitShared',
    'English is built in. Other language pairs may use the same packs.',
  );

  String get mlKitEmpty => _text(
    'libraryCare.mlKitEmpty',
    'No downloaded language packs.',
  );

  String get mlKitListFailed => _text(
    'libraryCare.mlKitListFailed',
    'Could not load installed language packs.',
  );

  String get mlKitBusy => _text(
    'libraryCare.mlKitBusy',
    'A language pack is in use or being updated. Try again when the operation finishes.',
  );

  String get mlKitRemoveFailed => _text(
    'libraryCare.mlKitRemoveFailed',
    'Could not confirm removal. Refresh the list before trying again.',
  );

  String get mlKitRemoveEffect => _text(
    'libraryCare.mlKitRemoveEffect',
    'Every language pair that uses this pack will need it downloaded again for offline translation.',
  );

  String get subtitleReviewCost => _text(
    'libraryCare.subtitleReviewCost',
    'The provider may charge for each batch of subtitle text, including retries.',
  );

  String get subtitleReviewSettings => _text(
    'libraryCare.subtitleReviewSettings',
    'Change engine or languages',
  );

  String get libraryCarePreviousModels => _text(
    'libraryCare.libraryCarePreviousModels',
    'Showing the previous model list.',
  );

  String get libraryCareEngine => _text(
    'libraryCare.libraryCareEngine',
    'Translation engine',
  );

  String get libraryCareServer => _text(
    'libraryCare.libraryCareServer',
    'Translation server',
  );

  String get libraryCareStopFailed => _text(
    'libraryCare.libraryCareStopFailed',
    'Could not confirm that sharing stopped. Try again or wait for the code to expire.',
  );

  String get libraryCareForgetPeer => _text(
    'libraryCare.libraryCareForgetPeer',
    'Remove this saved address? This does not revoke a code already shared.',
  );

  String get libraryCareProjectDraft => _text(
    'libraryCare.libraryCareProjectDraft',
    'Save or discard your project edits before changing connections.',
  );

  String get profileReviewChanges => _text(
    'libraryCare.profileReviewChanges',
    'Review profile changes',
  );

  String get profileFieldVisibility => _text(
    'libraryCare.profileFieldVisibility',
    'Changed profile fields may be public. Only share details you want others to see.',
  );

  String get profileActivityEmpty => _text(
    'libraryCare.profileActivityEmpty',
    'No recent activity.',
  );

  String get libraryCareKeyCleared => _text(
    'libraryCare.libraryCareKeyCleared',
    'The address changed. Enter the key for this project.',
  );

  String get libraryCareScheduleReview => _text(
    'libraryCare.libraryCareScheduleReview',
    'Schedule settings changed. Review them again before starting backups.',
  );

  String libraryCareScheduleInterval(int hours) => _text(
    'libraryCare.libraryCareScheduleInterval',
    'Backup interval in hours: {0}',
    [formatNumber(hours)],
  );

  String quoteResultsShown(int count) => _text(
    'libraryCare.quoteResultsShown',
    'Quotes shown: {0}',
    [formatNumber(count)],
  );

  String get quoteCompactList => _text(
    'libraryCare.quoteCompactList',
    'Compact list',
  );

  String get quoteCardGallery => _text(
    'libraryCare.quoteCardGallery',
    'Card gallery',
  );

  String get libraryCareUseLocalChapter => _text(
    'libraryCare.libraryCareUseLocalChapter',
    'Use local chapter',
  );

  String get libraryCareUseRemoteChapter => _text(
    'libraryCare.libraryCareUseRemoteChapter',
    'Use tracker chapter',
  );

  String get libraryCareGoalsChanged => _text(
    'libraryCare.libraryCareGoalsChanged',
    'Saved goals changed. Review your edits before saving again.',
  );

  String libraryCareUseGoal(int minutes) => _text(
    'libraryCare.libraryCareUseGoal',
    'Use saved value ({0} min)',
    [formatNumber(minutes)],
  );

  String get libraryCareCopyProfile => _text(
    'libraryCare.libraryCareCopyProfile',
    'Copy reading profile',
  );

  String get libraryCareLastSnapshot => _text(
    'libraryCare.libraryCareLastSnapshot',
    'Refresh failed. Showing the last loaded statistics.',
  );

  String get discordPublicApproval => _text(
    'libraryCare.discordPublicApproval',
    'I approve sharing this post publicly on Discord.',
  );

  String libraryCareOptional(String selected, String total) => _text(
    'libraryCare.optional',
    'Optional sections selected: {0} of {1}',
    [selected, total],
  );

  String libraryCareNotices(String count) =>
      _text('libraryCare.notices', 'Restore details ({0})', [count]);
}
