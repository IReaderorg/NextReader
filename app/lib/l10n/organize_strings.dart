part of 'app_strings.dart';

extension OrganizeStrings on AppStrings {
  String get organizeArchive =>
      _text('organize.archive', 'Archive');
  String get organizeUnarchive =>
      _text('organize.unarchive', 'Unarchive');
  String get organizePin =>
      _text('organize.pin', 'Pin to top');
  String get organizeUnpin =>
      _text('organize.unpin', 'Unpin');
  String get organizeArchived =>
      _text('organize.archived', 'Archived');
  String get organizePinned =>
      _text('organize.pinned', 'Pinned');
  String get organizeEmpty =>
      _text('organize.empty', 'Archive is empty');
  String get organizeHint =>
      _text('organize.hint', 'Archive books from the library or book menu. Your progress and notes stay saved.');
  String get organizeArchivedDone =>
      _text('organize.archivedDone', 'Moved to the archive');
  String get organizeRestored =>
      _text('organize.restored', 'Returned to the library');
  String get organizePinnedDone =>
      _text('organize.pinnedDone', 'Pinned to the top');
  String get organizeUnpinned =>
      _text('organize.unpinned', 'Pin removed');
  String get organizeLimit =>
      _text('organize.limit', 'Select up to 10,000 books at a time.');
}
