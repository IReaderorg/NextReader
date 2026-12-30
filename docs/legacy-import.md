# Importing an IReader or LNReader library backup

Keep the original backup and the original app. Choose a copy of the backup made through IReader’s local backup settings or LNReader’s local backup export. For IReader, a file ending in `.gz` can contain a ZIP archive; enable chapter metadata, chapter content and history in IReader, and download any chapters you want available offline before exporting. For LNReader, export a `.zip` backup (with `download.zip` enabled if you want offline chapter text).

## What the decoder returns

`engine/src/data/legacy.rs` (with `legacy/lnreader.rs` and `legacy/ireader_json.rs`) reads bytes into a `LegacyBackup` with books and warnings. It preserves source IDs, book and chapter keys, titles, authors, descriptions, cover references, category names, genres, chapter order, numbers, distinct fetch and upload dates, read flags, bookmarks, last page numbers and matching reading positions.

- Match books by source ID **and** book key. Within a book match chapters by key. Source IDs can be negative. Never rely on filenames or ZIP entry order.
- Missing chapter text stays explicitly absent. An empty library, invalid metadata, conflicting content or a damaged archive fails before any database writes. A metadata-only backup cannot recreate downloaded chapters.
- Page URLs and image, subtitle or video records are never executed or fetched. The decoder reports unsupported pages and ancillary data in warnings. It does not restore accounts, settings, trackers, themes or analytics.
- The newest matching history supplies its timestamp and a fractional position between zero and one. Keep the older last-page value separately. Legacy numeric history identifiers cannot be matched reliably to chapter keys. Numeric history progress represents reading duration in the old exporter.

## Verified wire formats

The reference paths below are relative to the original IReader repository. Backup sources live under `domain/src/commonMain/kotlin/ireader/domain/usecases/backup/`.

| Input | Source of truth | Mapping |
| --- | --- | --- |
| Full local ZIP | `v2/BackupOrchestrator.kt`, Android and desktop `BackupArchiveStreamer` implementations | `metadata.pb` or `metadata.proto.gz` contains library metadata. The current exporter adds raw protobuf `chapters/<sourceId>_<index>.pb` records only for books with downloaded content. |
| Metadata protobuf | `v2/BackupModels.kt`, `v2/BackupSerializer.kt` | Accept raw data and up to two gzip wrappers. The current payload version is 4. Kotlin may omit that default. Book, category and history lists use fields 3, 4 and 6. |
| Stable protobuf | `CreateBackup.kt`, `backup/Backup.kt`, `backup/BookProto.kt`, `backup/ChapterProto.kt` | Books and categories use fields 1 and 2. The stable exporter intentionally empties chapter content. Older string-list chapter content follows `backup/legecy/nineteensep/NineteenSepLegacy.kt`. |
| Text pages | `source-api/src/commonMain/kotlin/ireader/core/source/model/Page.kt` | Chapter field 10 holds serialized page JSON or the previous delimiter format. Text pages are joined in order. |
| IReader JSON | `domain-models/.../backup/LibraryBackup.kt`, `BackupModels.kt` | Accepts raw or gzipped JSON exports (`books`/`categories` or Google Drive `novels`/`chapters`/`readingProgress`). Settings, trackers and statistics are excluded with notices. |
| LNReader ZIP | `domain/.../backup/lnreader/LNReaderBackupParser.kt`, `ImportLNReaderBackup.kt` | Accepts `.zip` archives containing `Version.json`, `Category.json`, `Setting.json`, `NovelAndChapters/*.json`, and optional `download.zip` (or root `Novels/<source>/<novelId>/<chapterId>/index.html`). Derives a deterministic negative `source_id` per LNReader `pluginId`, strips HTML into plain text without fetching images or executing scripts, skips virtual default categories, and reports excluded settings. |

Old binary polymorphic page payloads and backups requiring checksum verification remain outside this decoder’s coverage. Use IReader to re-export in the current local format where possible.

## Restoring into Omnira

Choose the most complete backup first. Preview counts new shelf books, duplicates and new chapters without offline text. Warnings describe the entire backup, including skipped entries. Preview opens an existing database read-only and rolls back its snapshot. If the library has never been opened, it uses memory and leaves the database path untouched.

When you apply a restore, Omnira reads the backup again and checks identities inside a SQLite write transaction. An earlier preview can differ if the file or library has changed. All additions, memberships and source metadata commit together. A failed insert rolls the entire import back. Two concurrent imports of the same book can add it only once.

- Books with chapter records appear on the shelf. A chapter missing its text stays in the table of contents as unavailable. Its title, read flag and bookmark survive.
- Books without any chapter records are saved as metadata only. They stay off the shelf until a later backup supplies chapters under the same source ID and book key. If that IReader backup lacks an author, the book keeps its earlier author. A missing synopsis can come from the later backup.
- Existing shelf entries matching the same source ID and book key are skipped, even if a later backup has extra chapters or offline text. This keeps newer bookmarks, edits and reading positions intact.
- Restored books are marked as favorites. The reader resumes at the most recent matching history entry, falling back to the first unread chapter or the start of the book. Categories with the same trimmed name share an entry. A matching collection already in Omnira keeps its ID and existing members. History keeps each matched chapter’s latest dated visit. Grouping by book shows the newest one. Unknown fetch dates stay empty. Importing again leaves existing history and any cleared visits alone.
- `legacy_books` retains source IDs, keys, descriptions, cover URLs and original category names. `legacy_chapters` keeps chapter keys, original ordering, numbers, page positions, timestamps and progress. The restore process never opens the stored URLs or installs extensions.

## Recovering missing offline text

If you restored a metadata-only backup and later find a copy with offline
chapters, keep both files. Under **Backup and restore**, choose **Recover
missing text** and select the more complete IReader archive. Check the
eligible books and empty chapter counts. Select the books you want and
review the selection before choosing **Recover**. Older servers only
offer a separate confirmation to recover all matches. A selected
recovery cannot be retried as a whole-library restore.
On Android, approval stops scheduled backups. Review the folder and
turn the schedule on again when ready. Cancellation leaves it unchanged.

The original book, chapter keys and source ID must all match. Only empty,
unavailable chapters in the original import can receive text. A book that
has been linked to another source, even if the change was undone, or has
a pending download stays untouched. This preserves current text, titles,
notes, bookmarks, categories and progress. Recovery cannot add chapters
or install or contact a source.

A zero count means the selection has no eligible text. Ordinary restore
still skips duplicates. Use it for a new library or a portable Omnira
archive. If the decoder had to skip unsupported pages, recovery rejects
the whole file to avoid marking partial chapters as complete. Try a more
complete local archive. When a file or the matches change during review,
start a new review. [The command line](engineering/transfer-cli.md#recover-missing-ireader-text)
can run the same check in a private copy of the library.

## Reconnecting a restored book

The backup keys identify records in the old library. They do not establish which installed source should be trusted. IReader stores a signed 64-bit source number with the book's URL key and scopes each chapter URL key to its book. The original SQL indexes are in `data/src/commonMain/sqldelight/data/book.sq` and `chapter.sq`. The exporter preserves these keys verbatim, including relative paths and opaque identifiers.

Choose an enabled source and the edition to connect. Review the proposed chapter matches and newly listed chapters before applying. The review reads the existing library without changing it. Cancel to leave every link in place. A book that has only pending metadata needs an import with chapter records before it can be connected.

- A URL match requires the same source ID and a matching book key. A root-relative path is checked against the reviewed HTTPS origin. Query strings remain part of the key.
- A chapter title can suggest a match only when it occurs once in each table of contents after trimming and lowercasing. Chapter numbers, position and similar wording do not establish a match. If several old keys resolve to the same target URL, choose manually.
- Map each old chapter to at most one target, and each target to at most one old chapter. You can leave a chapter unlinked. At least one match is required to apply the plan. Unused target chapters appear at the end of the existing book in their source order.
- New links retain the local book ID, chapter positions, offline text, history, progress, bookmarks, notes, favorites and collections. If an old title, author or matched chapter heading falls outside the supported text limits, the shelf uses the reviewed edition’s value. Downloading a missing chapter requires an active link. An unmatched chapter keeps any saved text. An unavailable, unmatched chapter needs a later link before it can be downloaded.
- Applying checks the reviewed source, chosen matches and current chapter state again under one database write lock. A concurrent change can require a fresh review. A target already used by another book cannot be assigned.
- Undo restores the preceding set of source links. It keeps newly added chapters and downloads in the library, leaving chapters without an earlier link detached. A second migration replaces the earlier undo record. Undo is local to this device and unavailable if another book has since claimed the earlier source identity.

The original IReader keys remain available for duplicate checks. [Portable backups](backup.md) retain both identities without installing the source. The engine never contacts a source during review, apply, undo or restore.

## Limits and tests

File imports accept up to 2 GiB. The decoder limits expanded content to 4 GiB, retained metadata to 96 MiB, books to 10,000, chapters and histories to 100,000 each, and chapter text to 8 MiB. It stages large chapter bodies and nested archives in private temporary files. ZIP member names never become filesystem paths. The in-memory decoder for callers requesting all strings keeps its earlier 128 MiB input and 96 MiB expansion limits.

Leave space for the selected file, temporary data and the database transaction. Cancel during copying, review or import to abandon an unfinished restore. If storage fills up, free space and choose the original file again for a fresh review. The final SQLite commit cannot be cancelled.

Run `cargo test --locked --offline --test legacy --jobs 2` from `engine/` after dependency setup. Fixtures are synthetic protobuf records assembled independently from field numbers. They exercise stable metadata, old string pages, double-gzip metadata with history, and zipped text content. No personal backups are included.

Run `cargo test --locked --offline --test restore --test migration --jobs 2` to check preview isolation, read state and categories, duplicate imports, concurrent writers, rollback after an injected failure recovery of books saved without chapters, source replacement, ambiguous keys, undo and delayed downloads.
