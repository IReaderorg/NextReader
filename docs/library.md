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
- `ShelfMutations` is the native and preview repository contract for atomic writes. `ShelfCategoryEdits` stages a single membership delta. `ShelfTransfer` submits ordered pages of up to 128 book IDs for downloads. Source updates keep per-book approval and verification.
- `BookViewport`, `BookTile` and `BookCaption` have no library repository dependency. They receive layout, content, cover and action slots. `ReaderTabs` supports either an explicit or inherited controller. Chapter and shelf option sheets use the same `BookOptions` controls.

## Bulk downloads

Rust selects missing chapters with a source mapping in SQLite. **Download unread** also checks the stored read flag. A book with no eligible chapters is skipped. A book that exceeds the remaining capacity is rejected as a whole, leaving space for later books. **Stop** prevents the next page from being submitted. Use **Downloads** to pause or cancel work already accepted.

The queue groups pending chapters by book. A new selection can extend an active download or resume a stopped job when it includes all pending chapters. If any pending chapter falls outside the selection, that stopped job stays intact and counts as a skipped book. Resume or cancel the previous selection in **Downloads** before requesting a subset. A stale source link fails that job and lets the worker continue with the next book.

Each page commits its selections and queue snapshot together. A database error rolls back that page. Earlier pages remain usable. Flutter can retry the same selection after a failure.

### Measurement

On Windows, five paired runs with fresh SQLite files compared 500 individual `downloads_add` calls with four `downloads_add_books` pages. Each of the 500 books had 200 linked chapters. The last two were already available, leaving 99,998 eligible chapters. The test alternated run order, used an unoptimized Rust test build with debug symbols off and serialized each returned value with `serde_json::to_vec`.

| Selection | Median time | Range | Combined JSON response size |
| --- | ---: | ---: | ---: |
| Explicit ordinals per book | 4,034 ms | 3,777–4,247 ms | 11,879,529 bytes |
| Book IDs in pages | 404 ms | 384–425 ms | 120,420 bytes |

These figures exclude fixture creation, Flutter, transport, worker execution and network requests. They measure queue preparation on one development machine. From `engine/`, run `cargo test --locked -p nextreader_engine --test downloads shelf_download_five_hundred_books_keep_last_slot_for_a_smaller_selection -- --nocapture` to repeat the paged case and check the remaining capacity.

## Scope

The reference is IReader’s active `LibraryScreenSpec`, `LibraryContrtoller`, `LibraryOptionsSheet`, `LibrarySelectionBar`, `EditCategoriesDialog` and `LibraryPreferences`. The original Completed filter uses publication metadata. The current book summary cannot supply that value, language badges, source-name sorting or last-update and fetch timestamps. These controls are omitted. The current column override applies across orientations.

Run `flutter test --no-pub test/shelf test/chapters test/shelf_test.dart test/activity_test.dart test/preferences/library_display_test.dart` from `app/`. Native persistence is verified separately by the host integration suite.
