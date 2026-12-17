# NextReader library backups

Keep a private copy of your `.nrb` file. A backup includes the book text and reading history in the library. It is compressed and **unencrypted**. Only import backups you trust. Use [IReader backup import](legacy-import.md) for files exported by IReader.

## What travels with the library

- Book titles, authors, cover bytes, chapter order and offline text
- Chapter availability, read flags, bookmarks, addition and visit timestamps, favorites and reading positions
- Collections, including empty collections, and book memberships
- Linked source IDs, book and chapter URLs, synopsis and any downloaded chapters
- IReader source IDs, book and chapter keys, descriptions, saved URL references, original category names, chapter metadata and pending books without chapter records

The exporter reads one committed SQLite snapshot. Reading or editing the library later leaves the backup unchanged. It omits account credentials, extension code, source installations, app settings and the database file. Stored URLs stay inert during import. A chapter missing its offline text remains unavailable. Cleared history stays cleared, even when a book has a saved resume position. Libraries upgraded from v1 or v2 keep the known visit for each book. Older chapters without an addition date stay out of recent additions.

## Reviewing and merging

Preview verifies the entire file and reads the destination without writing to it. It reports new shelf books, duplicate entries and the number of newly imported chapters without offline content. Collections and pending IReader metadata are reported separately. Preview works before the first launch of a library.

Applying verifies the file again and checks for duplicates under a SQLite write lock. If the file or destination changed after preview, the counts can change. All imported records and links commit together. Any failed insert rolls back the merge. You can retry without clearing the library.

Matching uses the same digest as normal import. Two books with the same title and different chapter text can coexist. Local books use title, author, chapter headings and text. IReader books use source ID and book key. Linked books use a separate identity based on the exact source ID and canonical book URL. Existing matches keep their content, reading positions, bookmarks, favorites and memberships. A repeated entry in the file is skipped after its first occurrence. Collections with identical names are reused. An IReader record with no chapters stays off the shelf until an import supplies its chapters.

## Linked books

A linked book can be on the shelf before any text has been downloaded. Restoring it keeps the original table of contents, including chapters without offline data. You can read stored chapters offline. Refreshing a book or downloading additional chapters requires the matching approved source. Restoring a backup never installs a source or contacts its website.

Refreshing updates the metadata and chapter names. Existing chapter URLs keep their positions, downloads, bookmarks and read state. New URLs are appended in source order. A chapter omitted by the source remains in the library. Evicting one downloaded chapter clears only its offline text.

The engine accepts HTTPS URLs on the default port. Chapter URLs must share the book origin. Fragments, user credentials, IP addresses, single-label hosts and reserved local suffixes are rejected. The engine validates these keys without resolving DNS. Query strings are part of the identity and may contain sensitive data, so keep backups private. IReader imports retain their original keys separately. A numeric source ID or a matching title alone cannot establish a safe match to an installed source.

## Format and limits

Files start with the ASCII bytes `NextReader`, byte `0x1a` and a version byte. Libraries without linked books use `0x01`. Libraries containing linked books use `0x02` so older readers can reject unsupported source identities safely. NextReader accepts both versions. A single gzip stream follows. It contains a count header, collections, pending source records and then each book immediately followed by its chapters. Each record holds a four-byte little-endian length and a protobuf message. The wire definitions are in `engine/src/data/backup.rs`.

The decoder checks record sizes before decoding, verifies the gzip trailer, recomputes book identities and rejects trailing data. The integrity checks detect corruption. They do not authenticate who created the file. The importer never opens a backup as SQLite or runs SQL supplied by a file.

| Limit | Maximum |
| --- | ---: |
| File size | 128 MiB |
| Expanded record stream | 160 MiB |
| Books including pending metadata | 10,000 |
| Chapters across all books | 100,000 |
| Collections and memberships | 10,000 and 250,000 |
| Encoded book record including cover | 12 MiB |
| Cover | 8 MiB |
| Encoded chapter record | 33 MiB |
| Encoded pending IReader record | 2 MiB |
| Linked chapter text | 8 MiB per chapter |
| Linked chapter count | 10,000 per book |
| Book and chapter URLs | 4,096 UTF-8 bytes per URL |

Oversized libraries fail as a whole. Keep the original library until you have checked the restored one.

From `engine/`, run `cargo test --locked --offline --test backup --test linked --test restore --jobs 2` after dependency setup. The tests use temporary databases and synthetic records.
