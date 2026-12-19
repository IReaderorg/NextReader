# Library shelf

Long-press a book to select it. Further taps toggle books. **Select All**, **Invert Selection** and **Select Between** act on the current category or global search results in display order. Back leaves selection before closing a search. A failed write leaves the selection available for retry.

## Bulk actions

| Action | Effect |
| --- | --- |
| Change category | A mixed checkbox represents different memberships. Tap to include all selected books, tap again to exclude them, or tap once more to return to mixed. Apply sends only the changed memberships as one operation. |
| Mark as read or unread | Change chapter read flags while preserving reading positions, history and bookmarks. The snackbar offers Undo. Only a current, unused undo handle can restore the original flags. |
| Download or Download unread | Request missing chapters for linked books through the existing download queue. A local-only book needs no source request. Stop prevents further submissions. Use Downloads to pause or cancel previously queued work. |
| Remove | A confirmation identifies the change to favorites and categories. Books, notes, source links and downloaded chapters stay in the library. Permanent per-book removal is separate. |

Use the category manager to create a category or remove a category without deleting its books. The overflow menu includes **Update Category** for explicitly refreshing linked books in one category. Sources are checked again by the download service.

## Filters, sorting and display

The default order is title ascending. Tap a sort label a second time to reverse the order. Date Added follows the local insertion order, including restored books. Filter rows cycle through Show all, Show only and Hide. Active filters combine with AND. Unread includes any book with unread chapters. In Progress requires both read and unread chapters. Finished reading means every chapter is read. The publication status of an online title can differ.

Use **Display** to choose compact, comfortable, cover-only or list layout, automatic or explicit columns, chapter badges, a shortcut to the current chapter, category tabs and counts, and a resume card. The resume card starts off and stays hidden during incognito reading. Large text switches grids to list rows without changing the stored layout. Category taps and swipes remember the category ID. Reset changes the pending view. Apply saves it.

## Ownership

- `ShelfView` holds the user's chosen sort, filter and display preferences. Rust applies the search, category, sort and filter rules in `shelf_query`. The snapshot carries ordered IDs, counts and the initial page. Flutter requests further book summaries by ID with `shelf_page` as they enter the viewport. `ShelfSelection` handles selection gestures in display order.
- `ShelfMutations` is the native and preview repository contract for atomic writes. `ShelfCategoryEdits` stages a single membership delta. `ShelfTransfer` processes linked books sequentially and delegates fetching to the existing download service.
- `BookViewport`, `BookTile` and `BookCaption` have no library repository dependency. They receive layout, content, cover and action slots. `ReaderTabs` supports either an explicit or inherited controller. Chapter and shelf option sheets use the same `BookOptions` controls.

## Scope

The reference is IReader’s active `LibraryScreenSpec`, `LibraryContrtoller`, `LibraryOptionsSheet`, `LibrarySelectionBar`, `EditCategoriesDialog` and `LibraryPreferences`. The original Completed filter uses publication metadata. The current book summary cannot supply that value, language badges, source-name sorting or last-update and fetch timestamps. These controls are omitted. The current column override applies across orientations.

Run `flutter test --no-pub test/shelf test/chapters test/shelf_test.dart test/activity_test.dart test/preferences/library_display_test.dart` from `app/`. Native persistence is verified separately by the host integration suite.
