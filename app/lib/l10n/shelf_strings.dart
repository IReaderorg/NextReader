part of 'app_strings.dart';

extension ShelfStrings on AppStrings {
  String get shelfRevealCover => _text('shelf.revealCover', 'Reveal cover');
  String get shelfRefreshBookFailed =>
      _text('shelf.refreshBookFailed', 'Could not refresh this book.');
  String get shelfUndoExpired => _text(
    'shelf.undoExpired',
    'The chapters changed. Undo is no longer available.',
  );
  String get shelfUndoFailed =>
      _text('shelf.undoFailed', 'Could not restore the previous read status.');
  String get shelfMarkedRead => _text('shelf.markedRead', 'Marked as read');
  String get shelfMarkedUnread =>
      _text('shelf.markedUnread', 'Marked as unread');
  String get shelfUpdateFailed => _text(
    'shelf.updateFailed',
    'Could not update the selected books. Try again.',
  );
  String get shelfStopped => _text('shelf.stopped', 'Stopped');
  String shelfNewChapters(int count) => _plural(
    'shelf.newChapters',
    count,
    const {'one': '{0} new chapter', 'other': '{0} new chapters'},
  );
  String get shelfNoMissing =>
      _text('shelf.noMissing', 'No missing chapters to download.');
  String shelfTransferFailures(int count) =>
      _plural('shelf.transferFailures', count, const {
        'one': '{0} book could not be updated.',
        'other': '{0} books could not be updated.',
      });
  String get shelfCreateFirst =>
      _text('shelf.createFirst', 'Create a category first.');
  String get shelfCategoryUpdateFailed => _text(
    'shelf.categoryUpdateFailed',
    'Could not check the selected category for updates.',
  );
  String get shelfSearch => _text('shelf.search', 'Search library');
  String get desktopBrowserLock => _text(
    'shelf.desktopBrowserLock',
    'This library has two locks. Enter the code you set in the browser, then unlock the Windows app.',
  );
  String get desktopBrowserSecret =>
      _text('shelf.desktopBrowserSecret', 'Browser PIN or password');
  String get shelfDesktopBlocked => _text(
    'shelf.desktopBlocked',
    'Close the Omnira server and try again. If you locked this library in the browser, open it there to manage the lock.',
  );
  String get shelfUnavailable =>
      _text('shelf.unavailable', 'Library unavailable');
  String get shelfLoadFailed =>
      _text('shelf.loadFailed', 'Could not load your library. Try again.');
  String get shelfEmpty => _text('shelf.empty', 'Your library is empty');
  String get shelfCategoryEmpty =>
      _text('shelf.categoryEmpty', 'This category is empty');
  String get shelfFilterHint =>
      _text('shelf.filterHint', 'Try another search or change your filters.');
  String get shelfBrowseHint => _text(
    'shelf.browseHint',
    'Browse sources, or import a book or comic from your device.',
  );
  String get shelfCloseSearch => _text('shelf.closeSearch', 'Close search');
  String get shelfBrowseSources =>
      _text('shelf.browseSources', 'Browse sources');
  String shelfBookMissing(int id) => _text(
    'shelf.bookMissing',
    'Book #{0} was not found in your library.',
    [formatNumber(id)],
  );
  String get shelfSaveFailed => _text(
    'shelf.saveFailed',
    'Could not save your library settings. Try again.',
  );
  String get shelfFinished => _text('shelf.finished', 'Finished reading');
  String get shelfDateFetched => _text('shelf.dateFetched', 'Date Fetched');
  String get shelfStarted => _text('shelf.started', 'Started reading');
  String get shelfAutomatic =>
      _text('shelf.automatic', 'Show automatic categories');
  String get shelfOpenLast => _text('shelf.openLast', 'Open last chapter');
  String shelfBadge(String label, String formattedCount) =>
      _text('shelf.badge', '{0} {1}', [label, formattedCount]);
  String get shelfUnfile =>
      _text('shelf.unfile', 'Remove from favorites and categories?');
  String shelfUnfileDetails(int count) =>
      _plural('shelf.unfileDetails', count, const {
        'one': '{0} book selected.\n\nYour book, downloaded chapters, notes and reading history will stay in your library.',
        'other': '{0} books selected.\n\nYour books, downloaded chapters, notes and reading history will stay in your library.',
      });
}
