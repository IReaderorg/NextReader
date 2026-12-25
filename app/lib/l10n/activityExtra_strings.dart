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
}
