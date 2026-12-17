# Importing an IReader library backup

Keep the original backup and the original app. Choose a copy of the backup made through IReader’s local backup settings. A file ending in `.gz` can contain a ZIP archive. Enable chapter metadata, chapter content and history in IReader, and download any chapters you want available offline before exporting.

## What the decoder returns

`engine/src/data/legacy.rs` reads bytes into a `LegacyBackup` with books and warnings. It preserves source IDs, book and chapter keys, titles, authors, descriptions, cover references, category names, chapter order, numbers, read flags, bookmarks, last page numbers and matching reading positions.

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

Separate LNReader and cloud JSON formats, old binary polymorphic page payloads and backups requiring checksum verification are outside this decoder’s coverage. Use IReader to re-export in the current local format where possible.

## Restoring into NextReader

Choose the most complete backup first. Preview counts new shelf books, duplicates and new chapters without offline text. Warnings describe the entire backup, including skipped entries. Preview opens an existing database read-only and rolls back its snapshot. If the library has never been opened, it uses memory and leaves the database path untouched.

When you apply a restore, NextReader reads the backup again and checks identities inside a SQLite write transaction. An earlier preview can differ if the file or library has changed. All additions, memberships and source metadata commit together. A failed insert rolls the entire import back. Two concurrent imports of the same book can add it only once.

- Books with chapter records appear on the shelf. A chapter missing its text stays in the table of contents as unavailable. Its title, read flag and bookmark survive.
- Books without any chapter records are saved as metadata only. They stay off the shelf until a later backup supplies chapters under the same source ID and book key.
- Existing shelf entries matching the same source ID and book key are skipped, even if a later backup has extra chapters or offline text. This keeps newer bookmarks, edits and reading positions intact.
- Restored books are marked as favorites. The reader resumes at the most recent matching history entry, falling back to the first unread chapter or the start of the book. Categories with the same trimmed name share an entry. A matching collection already in NextReader keeps its ID and existing members. The activity screen shows the most recent matching chapter as visited. Older per-chapter timestamps stay in the original source metadata.
- `legacy_books` retains source IDs, keys, descriptions, cover URLs and original category names. `legacy_chapters` keeps chapter keys, original ordering, numbers, page positions, timestamps and progress. The restore process never opens the stored URLs or installs extensions.

## Limits and tests

Read at most `MAX_FILE_BYTES + 1` bytes from a selected file and reject input above 128 MiB. The decoder limits expanded payload data to 96 MiB, books to 10,000, chapters and histories to 100,000 each, and chapter text to 8 MiB. ZIP members stay in memory and never become filesystem paths.

Run `cargo test --locked --offline --test legacy --jobs 2` from `engine/` after dependency setup. Fixtures are synthetic protobuf records assembled independently from field numbers. They exercise stable metadata, old string pages, double-gzip metadata with history, and zipped text content. No personal backups are included.

Run `cargo test --locked --offline --test restore --jobs 2` to check preview isolation, read state and categories, duplicate imports, concurrent writers, rollback after an injected failure and recovery of books saved without chapters.
