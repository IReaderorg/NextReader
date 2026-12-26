part of 'app_strings.dart';

extension ActivityExtraStrings on AppStrings {
  String activitySelectDay(String label) => _text(
    'activityExtra.selectDay',
    'Select loaded updates for {0}',
    [label],
  );
  String activityUnselectDay(String label) =>
      _text('activityExtra.unselectDay', 'Deselect updates for {0}', [label]);
  String get activityDownloadLoaded =>
      _text('activityExtra.downloadLoaded', 'Download loaded updates');
  String get activityClearAllCategories => _text(
    'activityExtra.clearAllCategories',
    'Clear the updates feed for ALL categories, including those outside this filter? Books and reading progress will stay intact.',
  );
  String get activityBookmarksRemoved =>
      _text('activityExtra.bookmarksRemoved', 'Bookmarks removed');
  String get activityPausedBooks => _text(
    'activityExtra.pausedBooks',
    'Some downloads are paused. Resume them in Downloads.',
  );
  String get activityUpdateVisible =>
      _text('activityExtra.updateVisible', 'Update current view');
  String get activitySelectHistory =>
      _text('activityExtra.selectHistory', 'Select history entries');
  String get activityDeleteSelected =>
      _text('activityExtra.deleteSelected', 'Remove from history');
  String get activityDismissUpdates =>
      _text('activityExtra.dismissUpdates', 'Remove from Updates');
  String activityDismissUpdatesDetail(String count) => _text(
    'activityExtra.dismissUpdatesDetail',
    'Remove only the selected entries ({0})? Chapters, downloads, Date Fetched and reading history will stay intact.',
    [count],
  );
  String get activityDismissUpdatesFailed => _text(
    'activityExtra.dismissUpdatesFailed',
    'Could not remove the selected entries from Updates. Try again.',
  );
  String get activityDeleteBooksDetail => _text(
    'activityExtra.deleteBooksDetail',
    'Clear all history for the selected books, including visits outside the current filters? Reading progress will stay intact.',
  );
  String get activityDeleteVisitsDetail => _text(
    'activityExtra.deleteVisitsDetail',
    'Remove the selected chapter visits from history? Reading progress will stay intact.',
  );
  String get activityDeleteFailed => _text(
    'activityExtra.deleteFailed',
    'Could not remove these entries. Refresh history and select them again.',
  );
  String get activityTooMany =>
      _text('activityExtra.tooMany', 'Select up to 5,000 entries');
  String get activitySearchUpdates =>
      _text('activityExtra.activitySearchUpdates', 'Search updates');
  String get activityNoUpdateMatches =>
      _text('activityExtra.activityNoUpdateMatches', 'No matching updates');
  String get activitySearchUpdatesHint => _text(
    'activityExtra.activitySearchUpdatesHint',
    'Try a different book or chapter title.',
  );
  String get activityDateRange =>
      _text('activityExtra.activityDateRange', 'Choose dates');
  String activityDateSpan(String v0, String v1) =>
      _text('activityExtra.activityDateSpan', '{0} – {1}', [v0, v1]);
  String get activityShorterSearch => _text(
    'activityExtra.activityShorterSearch',
    'Use a shorter search term.',
  );
  String get activityClearAllFiltered => _text(
    'activityExtra.activityClearAllFiltered',
    'Clear the entire reading history, including visits outside these dates? Your reading progress will stay intact.',
  );
  String get activityBackToTop =>
      _text('activityExtra.activityBackToTop', 'Back to top');
  String activityReviewedHistory(String v0) => _text(
    'activityExtra.activityReviewedHistory',
    'Clear your entire reading history? This includes all visits outside any selected dates. Entries to remove: {0}. Reading progress and notes will stay intact.',
    [v0],
  );
  String activityReviewedUpdates(String v0) => _text(
    'activityExtra.activityReviewedUpdates',
    'Clear the Updates list across all categories? Entries to clear: {0}. Books, downloads and reading progress will stay intact.',
    [v0],
  );
  String get activityClearStale => _text(
    'activityExtra.activityClearStale',
    'The list changed. Nothing was cleared. Review the new entries and try again.',
  );
  String get activityClearUpgrade => _text(
    'activityExtra.activityClearUpgrade',
    'Update the reader server to preview and clear this list.',
  );
}
